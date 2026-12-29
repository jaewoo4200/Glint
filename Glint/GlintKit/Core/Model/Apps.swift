// GlintCore model · Apps: installed apps, the app catalog, installers and the apps overview.
import Foundation

public enum AppSource: String, Codable, Sendable, CaseIterable, Hashable {
    case appStore, iOSAppStore, setapp, steam, direct, system
}

public enum Removability: String, Codable, Sendable, Hashable {
    case removable
    case needsAdmin     // root-owned bundle (8 of 9 App Store apps here, Office, pkg installs)
    case system         // sealed volume, SF_RESTRICTED, or platformIdentifier + "anchor apple"
    case glintItself
}

public struct CodeSigningInfo: Codable, Sendable, Hashable {
    public var teamID: String?
    public var leafCertificateSummary: String?   // "Developer ID Application: <Org> (<TEAM>)"
    public var platformIdentifier: Int?          // kSecCodeInfoPlatformIdentifier (system apps: 26)
    public var satisfiesAnchorApple: Bool
    public var isAdHoc: Bool
    public var appGroups: [String]               // com.apple.security.application-groups

    public init(teamID: String? = nil, leafCertificateSummary: String? = nil, platformIdentifier: Int? = nil,
                satisfiesAnchorApple: Bool, isAdHoc: Bool, appGroups: [String]) {
        self.teamID = teamID
        self.leafCertificateSummary = leafCertificateSummary
        self.platformIdentifier = platformIdentifier
        self.satisfiesAnchorApple = satisfiesAnchorApple
        self.isAdHoc = isAdHoc
        self.appGroups = appGroups
    }
}

/// The CPU types of the bundle's main executable, read from its Mach-O header (read only: the bundle is never run or
/// changed). `.unknown`: no executable, not Mach-O, or only other CPU types.
public enum AppArchitecture: String, Codable, Sendable, CaseIterable, Hashable {
    case appleSilicon, intel, universal, unknown
}

/// Cache key: signature and embedded-ID work is skipped when unchanged.
public struct AppCacheKey: Codable, Sendable, Hashable {
    public var path: String
    public var inode: UInt64
    public var infoPlistModified: Date?
    public var bundleVersion: String?

    public init(path: String, inode: UInt64, infoPlistModified: Date? = nil, bundleVersion: String? = nil) {
        self.path = path
        self.inode = inode
        self.infoPlistModified = infoPlistModified
        self.bundleVersion = bundleVersion
    }
}

public struct InstalledApp: Codable, Sendable, Identifiable, Hashable {
    public var id: String { cacheKey.path }
    /// As listed (may be a symlink, e.g. Safari, or a Homebrew link into /opt/homebrew/Caskroom). If it is a
    /// symlink, only the link is disposed; resolvedURL is never disposed outside the app folders.
    public var url: URL
    public var resolvedURL: URL
    public var bundleID: BundleID?            // nil for some Steam shortcuts
    public var name: String                   // CFBundleDisplayName ?? CFBundleName ?? file name
    public var version: String?
    public var executableName: String?
    public var vendor: String?                // leaf cert org > copyright > iTunesMetadata artistName > bundle-ID org
    public var source: AppSource
    public var signing: CodeSigningInfo?
    public var embeddedBundleIDs: [BundleID]  // LoginItems, PlugIns, XPCServices, Helpers, Frameworks/*.app ...
    public var ownerUID: UInt32
    public var removability: Removability
    public var lastUsed: Date?                // kMDItemLastUsedDate (nil for ~2/3 of apps)
    public var lastActivityEstimate: Date?    // newest mtime: prefs plist, container dir itself, caches dir
    public var dateAdded: Date?
    public var bundleBytes: ByteCount?
    public var bundleBytesIsProvisional: Bool // Spotlight size until the allocated-size walk finishes
    /// Σ preselectable resources (uninstall mode), filled by the background size job after buildIndex.
    public var resourceBytes: ByteCount?
    public var resourceBytesIsProvisional: Bool
    public var cacheKey: AppCacheKey
    /// Filled by the enrichment pass; nil until then (and in caches written before it existed).
    public var architecture: AppArchitecture?

    public init(url: URL, resolvedURL: URL, bundleID: BundleID? = nil, name: String, version: String? = nil,
                executableName: String? = nil, vendor: String? = nil, source: AppSource,
                signing: CodeSigningInfo? = nil, embeddedBundleIDs: [BundleID], ownerUID: UInt32,
                removability: Removability, lastUsed: Date? = nil, lastActivityEstimate: Date? = nil,
                dateAdded: Date? = nil, bundleBytes: ByteCount? = nil, bundleBytesIsProvisional: Bool,
                resourceBytes: ByteCount? = nil, resourceBytesIsProvisional: Bool, cacheKey: AppCacheKey,
                architecture: AppArchitecture? = nil) {
        self.url = url
        self.resolvedURL = resolvedURL
        self.bundleID = bundleID
        self.name = name
        self.version = version
        self.executableName = executableName
        self.vendor = vendor
        self.source = source
        self.signing = signing
        self.embeddedBundleIDs = embeddedBundleIDs
        self.ownerUID = ownerUID
        self.removability = removability
        self.lastUsed = lastUsed
        self.lastActivityEstimate = lastActivityEstimate
        self.dateAdded = dateAdded
        self.bundleBytes = bundleBytes
        self.bundleBytesIsProvisional = bundleBytesIsProvisional
        self.resourceBytes = resourceBytes
        self.resourceBytesIsProvisional = resourceBytesIsProvisional
        self.cacheKey = cacheKey
        self.architecture = architecture
    }

    /// "total size" column and AppSortKey.size: bundle + resources; provisional while either part is.
    public var totalBytes: ByteCount? {
        guard let b = bundleBytes else { return nil }
        return b + (resourceBytes ?? 0)
    }
    public var totalBytesIsProvisional: Bool {
        bundleBytesIsProvisional || resourceBytesIsProvisional || resourceBytes == nil
    }
    public var effectiveLastUse: Date? { lastUsed ?? lastActivityEstimate ?? dateAdded }
    public func isUnused(now: Date, thresholdDays: Int) -> Bool {
        guard removability != .system, let d = effectiveLastUse else { return false }
        return now.timeIntervalSince(d) > Double(thresholdDays) * 86_400
    }
}

/// .unbounded: a dropped .updated would leave a row stale for good (.finished carries no data).
public enum AppCatalogEvent: Sendable {
    case listed([InstalledApp])        // folder scan (~15 ms), names + icons first
    case updated(InstalledApp)         // signature, Spotlight dates, bundle and resource sizes as they arrive
    case finished(count: Int)
    case failed(GlintError)
}

public protocol AppCataloging: Sendable {
    /// Bounded folder scan (depth 2, never into packages); Spotlight only per item; LaunchServices only for lookups.
    /// Takes no ignore list on purpose: ignored apps stay in the catalog so their files keep a claimant
    /// (otherwise they would turn into "leftovers"). Stores hide them with IgnoreMatcher.isIgnored(bundleID:).
    func scan() -> AsyncStream<AppCatalogEvent>
    func app(forBundleID id: BundleID) async -> InstalledApp?
    /// Changed bundle URLs under the app roots (FSEvents).
    func changes() -> AsyncStream<[URL]>
}

/// app-catalog-cache.json
public struct AppCatalogCache: Codable, Sendable, Hashable {
    public var version = 2
    public var apps: [InstalledApp]
    /// Last time each bundle id was seen in the catalog. An id seen within 30 days is never an orphan
    /// (app on an unplugged drive, run from a .dmg, deleted to be reinstalled, DerivedData build).
    public var lastSeen: [BundleID: Date]

    public init(version: Int = 2, apps: [InstalledApp], lastSeen: [BundleID: Date]) {
        self.version = version
        self.apps = apps
        self.lastSeen = lastSeen
    }
}

public struct InstallerFile: Sendable, Identifiable, Hashable {
    public var id: LocationKey
    public var url: URL
    public var kind: InstallerKind
    public var bytes: ByteCount
    public var whereFroms: [String]            // kMDItemWhereFroms
    public var matchingAppName: String?        // fuzzy file-name match against the catalog
    public var isMounted: Bool                 // its image is attached: refused (backing file is runtime-denied)
    /// admit against RootKind.installers(scope), origin .installer(kind), moveToTrash. Removed through
    /// Disposing.plan(module: .applications). On iCloud Desktop the candidate is CloudState.synced.
    public var candidate: Candidate?
    public var refusal: Refusal?

    public init(id: LocationKey, url: URL, kind: InstallerKind, bytes: ByteCount, whereFroms: [String],
                matchingAppName: String? = nil, isMounted: Bool, candidate: Candidate? = nil,
                refusal: Refusal? = nil) {
        self.id = id
        self.url = url
        self.kind = kind
        self.bytes = bytes
        self.whereFroms = whereFroms
        self.matchingAppName = matchingAppName
        self.isMounted = isMounted
        self.candidate = candidate
        self.refusal = refusal
    }
}

public protocol InstallerFinding: Sendable {
    /// NSMetadataQuery on kMDItemContentTypeTree (disk-image, installer-package-archive), sparse types excluded.
    func installers(in scopes: [InstallerScope], ignore: IgnoreMatcher) async -> [InstallerFile]
}

/// Applications summary tiles and the Smart Care apps tile; filled progressively (review while scanning).
public struct AppsOverview: Sendable, Hashable {
    public var appCount: Int
    public var unusedAppIDs: [String]          // ignored apps excluded
    public var leftovers: [LeftoverGroup]
    public var installers: [InstallerFile]
    public var isComplete: Bool
    public var scannedAt: Date
    /// The catalog as the scan has it so far (listed first, enriched when `catalogComplete`), so a store never runs
    /// a second catalog pass of its own.
    public var apps: [InstalledApp]
    public var catalogComplete: Bool
    public var catalogFailure: GlintError?

    public init(appCount: Int, unusedAppIDs: [String], leftovers: [LeftoverGroup], installers: [InstallerFile],
                isComplete: Bool, scannedAt: Date, apps: [InstalledApp] = [], catalogComplete: Bool = false,
                catalogFailure: GlintError? = nil) {
        self.appCount = appCount
        self.unusedAppIDs = unusedAppIDs
        self.leftovers = leftovers
        self.installers = installers
        self.isComplete = isComplete
        self.scannedAt = scannedAt
        self.apps = apps
        self.catalogComplete = catalogComplete
        self.catalogFailure = catalogFailure
    }
}

/// One producer for the overview so S19 and Overview apply the same unused / leftover / installer rules.
/// Live: AppsScanner (AppCataloging -> ResourceFinding -> InstallerFinding). Fake: GlintFakes.
public protocol AppsScanning: Sendable {
    /// .unbounded; each element is a fuller overview, the last one has isComplete == true.
    func overview(ignore: IgnoreMatcher, unusedDays: Int,
                  fullDiskAccess: FullDiskAccessStatus) -> AsyncStream<AppsOverview>
}

/// Applications manager secondary sidebar groups.
public enum AppGroup: Sendable, Hashable {
    case all, unused, selected, leftovers, installers
    case store(AppSource)
    case vendor(String)
}

/// .size sorts on InstalledApp.totalBytes (bundle + resources), provisional rows marked.
public enum AppSortKey: String, Codable, Sendable, Hashable { case name, size, lastUsed }
