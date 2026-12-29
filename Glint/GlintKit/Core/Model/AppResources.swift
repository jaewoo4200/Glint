// GlintCore model · AppResources: Library locations, app resources, the library index and leftovers.
import Foundation

public enum LibraryDomain: String, Codable, Sendable, Hashable { case user, local }

/// Where ResourceFinder looks. Path uses "~" for the home folder and "$..." for confstr dirs.
public enum LibraryLocation: String, Codable, Sendable, CaseIterable, Hashable {
    case userLibrary                      // ~/Library itself (a Disk Map / review root; its children are items)
    case appSupport, caches, preferences, byHostPreferences, savedState, containers, groupContainers,
         applicationScripts, httpStorages, webKit, cookies, logs, diagnosticReports, crashReporter,
         recentDocuments, userLaunchAgents, userPlugIns, darwinUserCache, darwinUserTemp, dotfiles, dotConfig
    case localAppSupport, localCaches, localPreferences, localLogs, localLaunchAgents, localLaunchDaemons,
         privilegedHelperTools, kernelExtensions, systemExtensions, localPlugIns, usersShared, receipts

    public var paths: [String] {
        switch self {
        case .userLibrary: ["~/Library"]
        case .appSupport: ["~/Library/Application Support"]
        case .caches: ["~/Library/Caches"]
        case .preferences: ["~/Library/Preferences"]
        case .byHostPreferences: ["~/Library/Preferences/ByHost"]
        case .savedState: ["~/Library/Saved Application State"]
        case .containers: ["~/Library/Containers"]
        case .groupContainers: ["~/Library/Group Containers"]
        case .applicationScripts: ["~/Library/Application Scripts"]
        case .httpStorages: ["~/Library/HTTPStorages"]
        case .webKit: ["~/Library/WebKit"]
        case .cookies: ["~/Library/Cookies"]
        case .logs: ["~/Library/Logs"]
        case .diagnosticReports: ["~/Library/Logs/DiagnosticReports"]
        case .crashReporter: ["~/Library/Application Support/CrashReporter"]
        case .recentDocuments:
            ["~/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"]
        case .userLaunchAgents: ["~/Library/LaunchAgents"]
        case .userPlugIns: ["~/Library/Internet Plug-Ins", "~/Library/PreferencePanes", "~/Library/Services",
                            "~/Library/QuickLook", "~/Library/Spotlight", "~/Library/Screen Savers",
                            "~/Library/Audio/Plug-Ins"]
        case .darwinUserCache: ["$DARWIN_USER_CACHE_DIR"]
        case .darwinUserTemp: ["$DARWIN_USER_TEMP_DIR"]
        case .dotfiles: ["~"]
        case .dotConfig: ["~/.config"]
        case .localAppSupport: ["/Library/Application Support"]
        case .localCaches: ["/Library/Caches"]
        case .localPreferences: ["/Library/Preferences"]
        case .localLogs: ["/Library/Logs"]
        case .localLaunchAgents: ["/Library/LaunchAgents"]
        case .localLaunchDaemons: ["/Library/LaunchDaemons"]
        case .privilegedHelperTools: ["/Library/PrivilegedHelperTools"]
        case .kernelExtensions: ["/Library/Extensions"]
        case .systemExtensions: ["/Library/SystemExtensions"]
        case .localPlugIns: ["/Library/Audio/Plug-Ins/HAL", "/Library/Internet Plug-Ins", "/Library/PreferencePanes",
                             "/Library/Frameworks"]
        case .usersShared: ["/Users/Shared"]
        case .receipts: ["/private/var/db/receipts"]
        }
    }

    public var domain: LibraryDomain {
        switch self {
        case .localAppSupport, .localCaches, .localPreferences, .localLogs, .localLaunchAgents, .localLaunchDaemons,
             .privilegedHelperTools, .kernelExtensions, .systemExtensions, .localPlugIns, .usersShared, .receipts:
            .local
        default: .user
        }
    }

    /// Never listed or opened without FDA (EPERM, or a "data from other apps" prompt every launch).
    public var requiresFullDiskAccess: Bool {
        switch self {
        case .containers, .groupContainers, .cookies, .recentDocuments: true
        default: false
        }
    }

    /// Removal needs the privileged step.
    public var needsAdmin: Bool {
        switch self {
        case .localLaunchAgents, .localLaunchDaemons, .privilegedHelperTools, .receipts: true
        default: false
        }
    }

    /// Shown, never disposed by Glint (Finder or the vendor's uninstaller handles them).
    public var isReportOnly: Bool { self == .kernelExtensions || self == .systemExtensions }
}

public enum ResourceKind: String, Codable, Sendable, CaseIterable, Hashable {
    case bundle, applicationSupport, caches, preferences, savedState, container, groupContainer,
         applicationScripts, httpStorage, webKit, cookies, logs, crashReport, recentDocuments,
         launchAgent, launchDaemon, privilegedHelper, plugIn, kernelExtension, systemExtension,
         temporaryCache, dotfile, sharedFiles, pkgReceipt

    /// Rebuilt by the app if it comes back. Only these may be preselected in leftovers mode or auto-run by
    /// Smart Care: a Container / Group Container / Application Support folder IS a sandboxed app's database.
    public var isRegenerable: Bool {
        switch self {
        case .caches, .logs, .httpStorage, .webKit, .savedState, .crashReport, .temporaryCache: true
        default: false
        }
    }
}

public enum MatchRule: String, Codable, Sendable, Hashable {
    case exactBundleID, launchdProgramInsideBundle, associatedBundleIdentifiers, embeddedBundleID,
         appGroupSoleClaimant, pkgReceiptFile, childOfBundleID, vendorFolderAppName, appNameFolder,
         appGroupSharedClaimants, teamPrefixSoleApp, sharedOrWeakName, teamPrefixShared, vendorPrefix, vendorFolder

    public var baseScore: Int {
        switch self {
        case .exactBundleID, .launchdProgramInsideBundle, .associatedBundleIdentifiers: 100
        case .embeddedBundleID, .appGroupSoleClaimant: 95
        case .pkgReceiptFile: 90
        case .childOfBundleID: 85
        case .vendorFolderAppName, .appNameFolder: 80
        case .appGroupSharedClaimants, .teamPrefixSoleApp: 60
        case .sharedOrWeakName: 40
        case .teamPrefixShared: 35
        case .vendorPrefix: 25
        case .vendorFolder: 20
        }
    }
}

public struct Evidence: Codable, Sendable, Hashable {
    public var rule: MatchRule
    public var detail: String

    public init(rule: MatchRule, detail: String) {
        self.rule = rule
        self.detail = detail
    }
}

public struct AppResource: Codable, Sendable, Identifiable, Hashable {
    public var id: LocationKey
    public var url: URL
    public var kind: ResourceKind
    public var location: LibraryLocation?     // nil for the bundle itself
    public var score: Int
    public var evidence: [Evidence]
    public var sharedWith: [BundleID]         // other installed claimants (entitlement, team, vendor prefix)
    public var needsAdmin: Bool
    public var tccProtected: Bool             // listed by name only; never opened or sized without FDA
    public var bytes: ByteCount?              // filled lazily
    /// What admit would refuse (contains a protected / ignored path, cloud, flags ...): shown, not checkable.
    /// Resources whose own path, bundle id or name is ignored never become AppResources (hard exclude).
    public var refusal: Refusal?

    public init(id: LocationKey, url: URL, kind: ResourceKind, location: LibraryLocation? = nil, score: Int,
                evidence: [Evidence], sharedWith: [BundleID], needsAdmin: Bool, tccProtected: Bool,
                bytes: ByteCount? = nil, refusal: Refusal? = nil) {
        self.id = id
        self.url = url
        self.kind = kind
        self.location = location
        self.score = score
        self.evidence = evidence
        self.sharedWith = sharedWith
        self.needsAdmin = needsAdmin
        self.tccProtected = tccProtected
        self.bytes = bytes
        self.refusal = refusal
    }

    public func isPreselected(mode: UninstallMode) -> Bool {
        guard score >= 80, sharedWith.isEmpty, !tccProtected, refusal == nil else { return false }
        return mode == .leftovers ? kind.isRegenerable : true
    }
}

public struct IndexEntry: Sendable, Hashable {
    public var location: LibraryLocation
    public var name: String
    public var url: URL
    public var isDirectory: Bool
    public var modified: Date?
    /// st_uid of the entry (nil when the listing did not report it): another owner means the privileged step.
    public var ownerUID: UInt32?

    public init(location: LibraryLocation, name: String, url: URL, isDirectory: Bool, modified: Date? = nil,
                ownerUID: UInt32? = nil) {
        self.location = location
        self.name = name
        self.url = url
        self.isDirectory = isDirectory
        self.modified = modified
        self.ownerUID = ownerUID
    }
}

public struct LaunchdJob: Codable, Sendable, Hashable {
    public var plistURL: URL
    public var label: String
    public var domain: LaunchdDomain
    public var program: String?
    public var firstArgument: String?         // ProgramArguments[0]; relative -> resolved against _PATH_STDPATH
    public var bundleProgram: String?         // SMAppService, relative to the owning app
    public var associatedBundleIDs: [BundleID]
    public var programExists: Bool?           // nil = unknown (/Volumes target, BundleProgram)
    public var isPlaceholder: Bool            // "{}" plist: name match only, never preselected

    public init(plistURL: URL, label: String, domain: LaunchdDomain, program: String? = nil,
                firstArgument: String? = nil, bundleProgram: String? = nil, associatedBundleIDs: [BundleID],
                programExists: Bool? = nil, isPlaceholder: Bool) {
        self.plistURL = plistURL
        self.label = label
        self.domain = domain
        self.program = program
        self.firstArgument = firstArgument
        self.bundleProgram = bundleProgram
        self.associatedBundleIDs = associatedBundleIDs
        self.programExists = programExists
        self.isPlaceholder = isPlaceholder
    }
}

public struct PkgReceipt: Codable, Sendable, Hashable {
    public var id: String
    public var volume: String
    public var location: String
    public var installDate: Date?             // pkgutil --pkg-info "install-time"
    public var sampleLeafPaths: [String]      // BOM leaf paths (regular files), at most PkgReceipt.maxLeafPaths
    public var isLive: Bool                   // some leaf payload file still exists

    public init(id: String, volume: String, location: String, installDate: Date? = nil, sampleLeafPaths: [String],
                isLive: Bool) {
        self.id = id
        self.volume = volume
        self.location = location
        self.installDate = installDate
        self.sampleLeafPaths = sampleLeafPaths
        self.isLive = isLive
    }

    // Receipt entries are used only for REGULAR files inside LibraryLocation roots and /Applications, never
    // directories. Preselected only if mtime <= installDate + 1 h; otherwise "modified after install", unchecked.
    public static let maxLeafPaths = 2_000
}

public struct PkgReceiptIndex: Codable, Sendable, Hashable {
    public var receiptsDirModified: Date      // rebuild when /var/db/receipts mtime changes (~4.4 s)
    public var receipts: [PkgReceipt]

    public init(receiptsDirModified: Date, receipts: [PkgReceipt]) {
        self.receiptsDirModified = receiptsDirModified
        self.receipts = receipts
    }
}

/// Names-only listing of every LibraryLocation, built once per Apps scan (~1 s).
public struct LibraryIndex: Sendable {
    public var builtAt: Date
    public var entries: [IndexEntry]
    public var access: [LibraryLocation: RootAccess]
    public var launchdJobs: [LaunchdJob]
    public var receipts: PkgReceiptIndex

    public init(builtAt: Date, entries: [IndexEntry], access: [LibraryLocation: RootAccess],
                launchdJobs: [LaunchdJob], receipts: PkgReceiptIndex) {
        self.builtAt = builtAt
        self.entries = entries
        self.access = access
        self.launchdJobs = launchdJobs
        self.receipts = receipts
    }
}

/// Confidence that the owner is gone. Says nothing about preselection: that depends on ResourceKind
/// (AppResource.isPreselected(mode: .leftovers) is true only for regenerable kinds).
public enum LeftoverStrength: String, Codable, Sendable, Hashable { case strong, medium, weak }

public struct LeftoverGroup: Codable, Sendable, Identifiable, Hashable {
    public var id: String                     // owner id / vendor prefix, e.g. "com.parallels"
    public var displayName: String
    public var strength: LeftoverStrength
    public var resources: [AppResource]
    public var totalBytes: ByteCount
    public var regenerableBytes: ByteCount    // what Overview may auto-run

    public init(id: String, displayName: String, strength: LeftoverStrength, resources: [AppResource],
                totalBytes: ByteCount, regenerableBytes: ByteCount) {
        self.id = id
        self.displayName = displayName
        self.strength = strength
        self.resources = resources
        self.totalBytes = totalBytes
        self.regenerableBytes = regenerableBytes
    }
}

public struct ResourceSizeUpdate: Sendable, Hashable {
    public var resourceID: LocationKey
    public var bytes: ByteCount

    public init(resourceID: LocationKey, bytes: ByteCount) {
        self.resourceID = resourceID
        self.bytes = bytes
    }
}

public protocol ResourceFinding: Sendable {
    func buildIndex() async throws(GlintError) -> LibraryIndex
    /// Classify against the WHOLE catalog (longest-prefix-wins, shared claimants, vendor folders).
    /// Ignored paths / bundle ids / names are dropped; resources containing an ignored path get `refusal`.
    func resources(for app: InstalledApp, in index: LibraryIndex, catalog: [InstalledApp],
                   ignore: IgnoreMatcher) async -> [AppResource]
    /// An id is orphaned only if: LaunchServices returns no URL, a Spotlight query kMDItemCFBundleIdentifier == id
    /// over local volumes finds nothing, AppCatalogCache.lastSeen[id] is absent or 30+ days old, and (Containers,
    /// with FDA) the MCMMetadataIdentifier matches no embedded id. Minus live receipts and SDK namespaces.
    /// Group Containers: weak, never preselected, shown only if no installed app's entitlements claim the group
    /// and its team prefix matches no installed app.
    func leftovers(in index: LibraryIndex, catalog: [InstalledApp], ignore: IgnoreMatcher) async -> [LeftoverGroup]
    /// Lazy sizing (TaskGroup width 4-6), skipping tccProtected entries. .unbounded (every size must land).
    func sizes(of resources: [AppResource]) -> AsyncStream<ResourceSizeUpdate>
}
