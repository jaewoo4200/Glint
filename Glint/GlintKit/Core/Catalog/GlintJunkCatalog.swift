// GlintCore catalog · GlintJunkCatalog: the Cleanup module's category data (research/DECISIONS.md D2).
//
// Data, not logic. Sources: the earlier Tidy catalog (verified roots on this Mac), PureMac's GUI + CLI catalogs
// (research/refs/puremac-catalog.json, MIT) as a checklist, and CleanMyMac 5's category set and rules from
// research/cmm5/SYNTHESIS.md §a.1 / §f.9 and catalog.json (behaviour level only). Rules of thumb:
//   - a path is owned by exactly one category (CatalogTests check it);
//   - regenerable caches/logs are removed permanently, anything a user might want back goes to the Trash;
//   - nothing that modifies an app bundle (language files, universal binaries); root-owned roots only in the
//     `system` group, every item of which the privileged helper disposes (DECISIONS D8-1), never smart-selected.
import Foundation

public enum GlintJunkCatalog {
    public enum Group {
        public static let userJunk = "userJunk"
        public static let developer = "developer"
        public static let devCaches = "devCaches"
        public static let trash = "trash"
        public static let appData = "appData"
        public static let system = "system"
    }

    public static let icloudTrashID = "icloudTrash"
    public static let electronCachesID = "electronCaches"
    public static let localSnapshotsID = "localSnapshots"
    public static let brokenLaunchAgentsID = "brokenLaunchAgents"
    public static let brokenLoginItemsID = "brokenLoginItems"
    /// The second line of an iCloud trash item that is not downloaded to this Mac (it frees nothing here).
    public static let cloudOnlyDetail = GlintLanguage.english ? "iCloud only" : "iCloud에만 있음"
    /// The detail of a device backup whose Info.plist is there but could not be read.
    public static let backupUnreadableDetail = GlintLanguage.english ? "Backup information unavailable" : "백업 정보를 읽지 못했어요"

    /// Children of ~/Library/Caches that are never offered: Apple system stores that regenerate expensively or
    /// hold account state, plus folders another category owns (so nothing is counted twice).
    public static let userCachesHidden: [NamePattern] = [
        .prefix("CloudKit"), .prefix("com.apple.bird"), .prefix("com.apple.cloudd"), .prefix("com.apple.containermanagerd"),
        .prefix("com.apple.akd"), .prefix("com.apple.nsurlsessiond"), .prefix("com.apple.Safari"), .prefix("FamilyCircle"),
        .exact("familycircled"), .exact("com.apple.HomeKit"), .exact("com.apple.homed"), .exact("com.apple.ap.adprivacyd"),
        .prefix("com.apple.FontRegistry"), .prefix("com.apple.spotlight"), .prefix("Spotlight"), .exact("com.apple.finder"),
        .prefix("com.apple.iCloud"), .prefix("com.apple.security"), .prefix("trustd"),
        .exact("pypoetry"),              // owned by devPython (contains virtualenvs)
        .exact("org.R-project.R"),       // renv libraries symlinked into projects
        .prefix("com.jaewoolee.Glint"),
        // Browser categories below inspect only named cache folders inside these trees.
        .exact("Google"), .exact("Microsoft Edge"), .exact("BraveSoftware"), .exact("Vivaldi"),
        .exact("company.thebrowser.Browser"), .exact("Firefox"), .exact("Chromium"), .exact("com.operasoftware.Opera"),
    ] + devCacheNamesUnderLibraryCaches.map { .exact($0) }

    /// Offered but never preselected under User Cache: Apple's own caches and caches that are expensive to rebuild.
    public static let userCachesUnchecked: [NamePattern] = [
        .prefix("com.apple."), .prefix("JetBrains"), .prefix("ms-playwright"), .suffix(".ShipIt"), .exact("Google"),
        .exact("Homebrew"), .exact("pip"),
    ]

    // MARK: Developer tool caches (PureMac CLI list, re-verified per item on this Mac at scan time)

    public struct DevTool: Sendable, Hashable {
        public var id: String
        public var paths: [String]
        public var preselect: Bool
        public var skipWhileRunning: [String]
    }

    public static let devTools: [DevTool] = [
        DevTool(id: "devHomebrew", paths: ["~/Library/Caches/Homebrew"], preselect: true, skipWhileRunning: ["brew"]),
        DevTool(id: "devNode", paths: ["~/.npm/_cacache", "~/.npm/_logs", "~/Library/Caches/Yarn", "~/.cache/yarn",
                                       "~/.yarn/berry/cache", "~/Library/pnpm/store", "~/.pnpm-store", "~/.cache/pnpm",
                                       "~/.bun/install/cache", "~/Library/Caches/deno", "~/.cache/deno",
                                       "~/Library/Caches/node-gyp", "~/.cache/node-gyp", "~/Library/Caches/electron",
                                       "~/Library/Caches/electron-builder", "~/.cache/puppeteer",
                                       "~/Library/Caches/ms-playwright", "~/.cache/ms-playwright"],
                preselect: true, skipWhileRunning: ["node", "npm", "pnpm", "yarn", "bun", "deno"]),
        DevTool(id: "devPython", paths: ["~/Library/Caches/pip", "~/.cache/pip", "~/Library/Caches/pypoetry/cache",
                                         "~/.cache/pypoetry/cache", "~/.cache/uv", "~/Library/Caches/uv"],
                preselect: true, skipWhileRunning: ["pip", "pip3", "uv", "poetry"]),
        DevTool(id: "devRust", paths: ["~/.cargo/registry/cache", "~/.cargo/registry/index", "~/.cargo/git/db",
                                       "~/.cargo/git/checkouts"], preselect: true, skipWhileRunning: ["cargo", "rustc"]),
        DevTool(id: "devGo", paths: ["~/Library/Caches/go-build", "~/go/pkg/mod/cache"], preselect: true, skipWhileRunning: ["go"]),
        DevTool(id: "devJVM", paths: ["~/.gradle/caches", "~/.gradle/daemon", "~/.gradle/wrapper/dists"], preselect: true,
                skipWhileRunning: ["java", "gradle"]),
        DevTool(id: "devApple", paths: ["~/Library/Caches/CocoaPods", "~/Library/Caches/org.swift.swiftpm"], preselect: true,
                skipWhileRunning: ["pod", "swift-build", "com.apple.dt.Xcode"]),
        DevTool(id: "devEditors", paths: ["~/Library/Application Support/Code/Cache", "~/Library/Application Support/Code/CachedData",
                                          "~/Library/Application Support/Code/CachedExtensionVSIXs", "~/Library/Application Support/Code/logs",
                                          "~/Library/Application Support/Cursor/Cache", "~/Library/Application Support/Cursor/CachedData",
                                          "~/Library/Application Support/Cursor/logs", "~/Library/Caches/JetBrains", "~/Library/Logs/JetBrains"],
                preselect: true, skipWhileRunning: ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "JetBrains"]),
        DevTool(id: "devContainers", paths: ["~/Library/Containers/com.docker.docker/Data/cache", "~/Library/Containers/com.docker.docker/Data/log",
                                             "~/Library/Containers/com.docker.docker/Data/tmp", "~/Library/Group Containers/group.com.docker/Caches",
                                             "~/.docker/cli-plugins/.cache", "~/.docker/buildx/cache", "~/.orbstack/log",
                                             "~/Library/Caches/dev.kdrag0n.MacVirt", "~/Library/Logs/OrbStack"],
                preselect: true, skipWhileRunning: ["com.docker.docker", "dev.kdrag0n.MacVirt", "docker", "orbstack"]),
        DevTool(id: "devAI", paths: ["~/.ollama/logs", "~/Library/Caches/ollama", "~/Library/Caches/com.electron.ollama",
                                     "~/.lmstudio/server-logs"], preselect: true, skipWhileRunning: ["ollama", "com.electron.ollama", "LM Studio"]),
        DevTool(id: "devModelDownloads", paths: ["~/.cache/huggingface/hub", "~/.cache/huggingface/datasets", "~/.cache/huggingface/xet"],
                preselect: false, skipWhileRunning: []),
        DevTool(id: "devPackageStores", paths: ["~/.m2/repository", "~/.nuget/packages", "~/.local/share/NuGet/http-cache",
                                                "~/.pub-cache", "~/.cache/mise"], preselect: false, skipWhileRunning: []),
    ]

    /// Names directly under ~/Library/Caches (or ~/Library/Logs) that a developer category owns.
    static var devCacheNamesUnderLibraryCaches: [String] {
        devTools.flatMap(\.paths).compactMap { path in
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count == 4, parts[0] == "~", parts[1] == "Library", parts[2] == "Caches" else { return nil }
            return parts[3]
        }
    }

    static var devLogNamesUnderLibraryLogs: [String] {
        devTools.flatMap(\.paths).compactMap { path in
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count == 4, parts[0] == "~", parts[1] == "Library", parts[2] == "Logs" else { return nil }
            return parts[3]
        }
    }

    // MARK: The catalog

    public static let catalog: [JunkCategoryDefinition] = userJunk + browserCaches + developer + systemCategories + devCaches + trash + appData

    /// Cache-only profile allowlist. Cookies, passwords, sessions, IndexedDB and service-worker storage are absent.
    /// Keep browser ownership on each candidate, so a browser reopened after scanning also blocks execution.
    public static let browserCaches: [JunkCategoryDefinition] = {
        let chromium: [(String, String, String)] = [
            ("browserChrome", "Google/Chrome", "com.google.Chrome"),
            ("browserChromium", "Chromium", "org.chromium.Chromium"),
            ("browserEdge", "Microsoft Edge", "com.microsoft.edgemac"),
            ("browserBrave", "BraveSoftware/Brave-Browser", "com.brave.Browser"),
            ("browserVivaldi", "Vivaldi", "com.vivaldi.Vivaldi"),
            ("browserArc", "Arc/User Data", "company.thebrowser.Browser"),
        ]
        var categories = chromium.map { id, directory, bundle in
            let cacheDirectory = id == "browserArc" ? "company.thebrowser.Browser" : directory
            let patterns = ["~/Library/Application Support/\(directory)", "~/Library/Caches/\(cacheDirectory)"].flatMap { base in
                ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache"].map { "\(base)/*/\($0)" }
                    + ["GrShaderCache", "ShaderCache", "GraphiteDawnCache"].map { "\(base)/\($0)" }
            }
            return JunkCategoryDefinition(id: id, group: Group.userJunk,
                roots: patterns.map { $0.contains("*") ? .glob($0, requiresFullDiskAccess: false) : .item($0, requiresFullDiskAccess: false) }, risk: .low,
                disposal: .removePermanently, smartSelect: [.ownerNotRunning, .notModifiedFor(days: 1)],
                skipWhileRunning: [bundle])
        }
        let opera = ["~/Library/Caches/com.operasoftware.Opera", "~/Library/Application Support/com.operasoftware.Opera"].flatMap { base in
            ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache",
             "GrShaderCache", "ShaderCache", "GraphiteDawnCache"].map { "\(base)/\($0)" }
        }
        categories.append(.init(id: "browserOpera", group: Group.userJunk,
            roots: opera.map { .item($0, requiresFullDiskAccess: false) }, risk: .low,
            disposal: .removePermanently, smartSelect: [.ownerNotRunning, .notModifiedFor(days: 1)],
            skipWhileRunning: ["com.operasoftware.Opera"]))
        categories.append(.init(id: "browserFirefox", group: Group.userJunk,
            roots: [.glob("~/Library/Caches/Firefox/Profiles/*/cache2", requiresFullDiskAccess: false)],
            risk: .low, disposal: .removePermanently, smartSelect: [.ownerNotRunning, .notModifiedFor(days: 1)],
            skipWhileRunning: ["org.mozilla.firefox"]))
        categories.append(.init(id: "browserSafari", group: Group.userJunk,
            roots: [.children(of: "~/Library/Caches/com.apple.Safari", requiresFullDiskAccess: true)],
            risk: .low, disposal: .removePermanently, smartSelect: [.ownerNotRunning, .notModifiedFor(days: 1)],
            skipWhileRunning: ["com.apple.Safari"]))
        return categories
    }()

    public static let userJunk: [JunkCategoryDefinition] = [
        .init(id: "userCaches", group: Group.userJunk,
              roots: [.children(of: "~/Library/Caches", requiresFullDiskAccess: false),
                      .glob("~/Library/Containers/*/Data/Library/Caches/*", requiresFullDiskAccess: true),
                      .glob("~/Library/Group Containers/*/Library/Caches/*", requiresFullDiskAccess: true)],
              risk: .low, disposal: .removePermanently, smartSelect: [.ownerNotRunning],
              hidden: userCachesHidden, unchecked: userCachesUnchecked),
        .init(id: "userLogs", group: Group.userJunk,
              roots: [.children(of: "~/Library/Logs", requiresFullDiskAccess: false),
                      .children(of: "~/Library/Logs/DiagnosticReports", requiresFullDiskAccess: false),
                      .glob("~/Library/Containers/*/Data/Library/Logs/*", requiresFullDiskAccess: true)],
              risk: .low, disposal: .removePermanently, smartSelect: [.notModifiedFor(days: 7), .ownerNotRunning],
              hidden: [.exact("DiagnosticReports"), .prefix("Glint")] + devLogNamesUnderLibraryLogs.map { .exact($0) }),
        .init(id: "savedState", group: Group.userJunk,
              roots: [.children(of: "~/Library/Saved Application State", requiresFullDiskAccess: false)],
              risk: .low, disposal: .removePermanently, smartSelect: [.never],
              unchecked: [.prefix("com.apple.")], enabledByDefault: false),
        .init(id: "httpStorages", group: Group.userJunk,
              roots: [.children(of: "~/Library/HTTPStorages", requiresFullDiskAccess: false)],
              risk: .medium, disposal: .removePermanently, smartSelect: [.never], enabledByDefault: false),
        .init(id: "brokenPreferences", group: Group.userJunk,
              roots: [.children(of: "~/Library/Preferences", requiresFullDiskAccess: false),
                      .children(of: "~/Library/Preferences/ByHost", requiresFullDiskAccess: false)],
              risk: .medium, disposal: .moveToTrash, smartSelect: [.brokenAndOlderThan(days: 30), .ownerNotRunning],
              hidden: [.suffix(".lockfile")], unchecked: [.prefix("com.apple.")], enabledByDefault: false,
              brokenCheck: .preferencesPlist),
        // The disposal engine boots a job out first when launchd runs it from this very plist (bootsOutLaunchdJob).
        .init(id: brokenLaunchAgentsID, group: Group.userJunk,
              roots: [.children(of: "~/Library/LaunchAgents", requiresFullDiskAccess: false)],
              risk: .medium, disposal: .moveToTrash, smartSelect: [.brokenAndOlderThan(days: 1)],
              unchecked: [.prefix("com.apple.")], enabledByDefault: false, brokenCheck: .launchdJob),
        // Classic "open at login" entries whose target is gone (ClassicLoginItemTarget, the rule 성능 lists them by).
        // Not files: one tool row per entry, unregistered by id and URL (the app, if any, is never touched). New: no
        // preselection.
        .init(id: brokenLoginItemsID, group: Group.userJunk, roots: [.tool(.brokenLoginItems)],
              risk: .medium, disposal: .tool(.unregisterClassicLoginItem(itemID: 0, url: nil)), smartSelect: [.never],
              enabledByDefault: false),
        // SYNTHESIS a.1.1 / f.9 item 4: Cache, Code Cache and GPUCache of installed Electron apps only, never the app's
        // whole Application Support folder. Each item's owner is its app (re-checked before disposal). New: no
        // preselection.
        .init(id: electronCachesID, group: Group.userJunk, roots: [.electronCaches],
              risk: .low, disposal: .removePermanently, smartSelect: [.ownerNotRunning, .never]),
    ]

    /// The cache folders `RootSpec.electronCaches` offers inside an Electron app's Application Support folder.
    public static let electronCacheLeaves = ["Cache", "Code Cache", "GPUCache"]

    public static let developer: [JunkCategoryDefinition] = [
        .init(id: "xcodeDerivedData", group: Group.developer,
              roots: [.children(of: "~/Library/Developer/Xcode/DerivedData", requiresFullDiskAccess: false)],
              risk: .low, disposal: .removePermanently, smartSelect: [.ownerNotRunning],
              hidden: [.exact("ModuleCache.noindex")],
              skipWhileRunning: ["com.apple.dt.Xcode", "xcodebuild", "swift-build", "swift-frontend"]),
        .init(id: "xcodeArchives", group: Group.developer,
              roots: [.glob("~/Library/Developer/Xcode/Archives/*/*.xcarchive", requiresFullDiskAccess: false)],
              risk: .high, disposal: .moveToTrash, smartSelect: [.never]),
        .init(id: "xcodeDeviceSupport", group: Group.developer,
              roots: ["iOS", "watchOS", "tvOS", "visionOS", "macOS"].map {
                  .children(of: "~/Library/Developer/Xcode/\($0) DeviceSupport", requiresFullDiskAccess: false) },
              risk: .low, disposal: .removePermanently, smartSelect: [.notModifiedFor(days: 90), .ownerNotRunning],
              skipWhileRunning: ["com.apple.dt.Xcode"]),
        .init(id: "simulatorCaches", group: Group.developer,
              roots: [.children(of: "~/Library/Developer/CoreSimulator/Caches", requiresFullDiskAccess: false)],
              risk: .low, disposal: .removePermanently, smartSelect: [.ownerNotRunning],
              skipWhileRunning: ["com.apple.iphonesimulator", "com.apple.CoreSimulator.CoreSimulatorService"]),
        .init(id: "xcodePreviews", group: Group.developer,
              roots: [.children(of: "~/Library/Developer/Xcode/UserData/Previews", requiresFullDiskAccess: false)],
              risk: .low, disposal: .removePermanently, smartSelect: [.ownerNotRunning],
              skipWhileRunning: ["com.apple.dt.Xcode"]),
        .init(id: "xctestDevices", group: Group.developer,
              roots: [.children(of: "~/Library/Developer/XCTestDevices", requiresFullDiskAccess: false)],
              risk: .low, disposal: .removePermanently, smartSelect: [.ownerNotRunning],
              skipWhileRunning: ["com.apple.dt.Xcode", "xcodebuild"]),
        .init(id: "xcodeDocumentationCache", group: Group.developer,
              roots: [.children(of: "~/Library/Developer/Xcode/DocumentationCache", requiresFullDiskAccess: false)],
              risk: .low, disposal: .removePermanently, smartSelect: [.ownerNotRunning],
              skipWhileRunning: ["com.apple.dt.Xcode"]),
        .init(id: "xcodeDeviceLogs", group: Group.developer,
              roots: [.children(of: "~/Library/Developer/Xcode/iOS Device Logs", requiresFullDiskAccess: false)],
              risk: .low, disposal: .removePermanently, smartSelect: [.notModifiedFor(days: 30), .ownerNotRunning],
              skipWhileRunning: ["com.apple.dt.Xcode"]),
        // Tool-backed (SYNTHESIS a.1 "Xcode Junk: Simulators / Runtimes"): device folders whose runtime is gone (simctl
        // says unavailable AND no runtime of that identifier exists in any state; ToolRunner), removed by
        // `simctl delete`; runtime disk images (/Library/Developer/CoreSimulator/Images/<id>.dmg, root-owned) simctl
        // reports as unusable, removed by `simctl runtime delete`. Only rows the tool lists become items.
        .init(id: "xcodeSimulators", group: Group.developer,
              roots: [.children(of: "~/Library/Developer/CoreSimulator/Devices", requiresFullDiskAccess: false),
                      .tool(.unavailableSimulators)],
              risk: .low, disposal: .tool(.simctlDelete(udids: [])), smartSelect: [.always, .ownerNotRunning],
              skipWhileRunning: ["com.apple.iphonesimulator"]),
        .init(id: "simulatorRuntimes", group: Group.developer,
              roots: [.children(of: "/Library/Developer/CoreSimulator/Images", requiresFullDiskAccess: false),
                      .tool(.unusableRuntimes)],
              risk: .medium, disposal: .tool(.simctlRuntimeDelete(identifier: "", dryRun: false)), smartSelect: [.never]),
    ]

    public static let devCaches: [JunkCategoryDefinition] = devTools.map { tool in
        JunkCategoryDefinition(id: tool.id, group: Group.devCaches,
                               roots: tool.paths.map { .item($0, requiresFullDiskAccess: $0.contains("/Library/Containers/") || $0.contains("/Library/Group Containers/")) },
                               risk: tool.preselect ? .low : .medium, disposal: .removePermanently,
                               smartSelect: tool.preselect ? [.ownerNotRunning] : [.never],
                               skipWhileRunning: tool.skipWhileRunning)
    }

    public static let trash: [JunkCategoryDefinition] = [
        // Emptying the Trash removes Glint's own safety net: never smart-selected unless the user opted in,
        // and never for items Glint itself trashed in the last 30 days.
        .init(id: "userTrash", group: Group.trash, roots: [.children(of: "~/.Trash", requiresFullDiskAccess: true)],
              risk: .medium, disposal: .removePermanently,
              smartSelect: [.recommendedOptIn, .notTrashedByGlintWithin(days: 30)]),
        .init(id: "volumeTrash", group: Group.trash, roots: [.mountedVolumeTrashes],
              risk: .medium, disposal: .removePermanently,
              smartSelect: [.recommendedOptIn, .notTrashedByGlintWithin(days: 30)]),
        // iCloud Drive's trashes (trash-and-mail review §3.1, H3): emptying them deletes the files on every device, and
        // items may be dataless (size 0 here, "iCloud에만 있음"). The direct children of these trash folders are the
        // only Mobile Documents paths any module may dispose of (ICloudTrashRule); never selected, not even by the
        // "include the Trash in recommendations" opt-in, and off by default.
        .init(id: icloudTrashID, group: Group.trash,
              roots: [.children(of: "~/Library/Mobile Documents/com~apple~CloudDocs/.Trash", requiresFullDiskAccess: true),
                      .children(of: "~/Library/Mobile Documents/.Trash", requiresFullDiskAccess: true),
                      .glob("~/Library/Mobile Documents/*/Documents/.Trash/*", requiresFullDiskAccess: true)],
              risk: .high, disposal: .removePermanently, smartSelect: [.never], enabledByDefault: false),
    ]

    public static let appData: [JunkCategoryDefinition] = [
        .init(id: "mailDownloads", group: Group.appData,
              roots: [.children(of: "~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", requiresFullDiskAccess: true),
                      .children(of: "~/Library/Mail Downloads", requiresFullDiskAccess: true)],
              // Attachments the user edited after saving stay (SYNTHESIS a.1.2: created == modified).
              risk: .medium, disposal: .moveToTrash,
              smartSelect: [.unmodifiedSinceCreation, .notModifiedFor(days: 30), .ownerNotRunning],
              skipWhileRunning: ["com.apple.mail"]),
        .init(id: "iosBackups", group: Group.appData,
              roots: [.children(of: "~/Library/Application Support/MobileSync/Backup", requiresFullDiskAccess: true)],
              risk: .high, disposal: .moveToTrash, smartSelect: [.never], itemInfo: .deviceBackup),
    ]

    /// Root-owned caches and logs (CMM "System Cache" / "System Logs", catalog junk.systemCaches / systemLogs).
    /// Listed and sized as the user (the roots are world-readable); a child the user cannot read is sized by the
    /// helper's `.list` when it is enabled (JunkScanner+Helper). Disposed only through the helper
    /// (HelperRules re-checks the kind, the inode and SIP). Never smart-selected; Apple's own entries stay unchecked.
    public static let systemCategories: [JunkCategoryDefinition] = [
        .init(id: "systemCaches", group: Group.system,
              roots: [.children(of: "/Library/Caches", requiresFullDiskAccess: false)],
              risk: .medium, disposal: .removePermanently, smartSelect: [.never],
              hidden: [.prefix("com.apple.iconservices"), .prefix("com.apple.desktop"), .exact("Desktop Pictures")],
              unchecked: [.prefix("com.apple.")], enabledByDefault: false, helperKind: .systemCacheEntry),
        .init(id: "systemLogs", group: Group.system,
              roots: [.children(of: "/Library/Logs", requiresFullDiskAccess: false),
                      .children(of: "/private/var/log/asl", requiresFullDiskAccess: false)],
              risk: .medium, disposal: .removePermanently, smartSelect: [.never],
              hidden: [.exact("DiagnosticReports"), .exact("CrashReporter"), .prefix("com.apple.")],
              minimumBytes: 10 * 1024, enabledByDefault: false, helperKind: .systemLogEntry),
        // Time Machine local snapshots of the start-up disk, one row per `tmutil listlocalsnapshots /` entry, removed by
        // `tmutil deletelocalsnapshots <date>` (re-listed right before). No size (tmutil reports none): the row shows
        // its date. Checkup counts snapshots in its performance area, never here.
        .init(id: localSnapshotsID, group: Group.system, roots: [.tool(.localSnapshots)],
              risk: .high, disposal: .tool(.tmutilDeleteLocalSnapshot(date: "")), smartSelect: [.never],
              enabledByDefault: false),
    ]

    /// Categories whose items are launchd job plists: the disposal engine boots the job out before the Trash step.
    public static let launchdJobCategories: Set<String> = [brokenLaunchAgentsID]

    public static func bootsOutLaunchdJob(_ origin: CandidateOrigin) -> Bool {
        if case .junk(let category) = origin { return launchdJobCategories.contains(category) }
        return false
    }

    // MARK: Ownership

    /// True when a category other than `excluding` already offers `path` ("~"-relative), so a dynamic source
    /// (Electron apps) never counts it twice: an `.item` path, a glob match, or an unhidden child of a `.children` root.
    public static func isOwnedByAnotherCategory(_ path: String, excluding id: String) -> Bool {
        let components = path.split(separator: "/").map(String.init)
        for def in catalog where def.id != id {
            for spec in def.roots {
                switch spec {
                case .item(let p, _):
                    if p == path { return true }
                case .glob(let pattern, _):
                    let parts = pattern.split(separator: "/").map(String.init)
                    if parts.count == components.count,
                       zip(parts, components).allSatisfy({ NamePattern.glob($0.0)($0.1) }) { return true }
                case .children(let root, _):
                    if (path as NSString).deletingLastPathComponent == root,
                       !def.hidden.matches((path as NSString).lastPathComponent) { return true }
                case .mountedVolumeTrashes, .tool, .electronCaches:
                    continue
                }
            }
        }
        return false
    }
}
