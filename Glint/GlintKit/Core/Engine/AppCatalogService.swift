// GlintCore engine · AppCatalogService: the installed-app inventory behind the Applications module.
// Pass 1 lists the app folders (names, bundle ids, versions: ~tens of ms); pass 2 fills signing, Spotlight dates,
// embedded bundle ids, the main executable's architecture (MachOArchitectureReader, read only) and allocated sizes a
// few apps at a time, emitting `.updated` per app.
import Darwin
import Foundation
import Security

public struct AppCatalogService: AppCataloging {
    public struct Folder: Sendable, Hashable {
        public var url: URL
        public var depth: Int          // 1: direct .app children; 2: also one level of subfolders (Utilities, vendor)
        public var source: AppSource?  // forced source (Setapp, Steam), else detected per app
        public init(url: URL, depth: Int = 2, source: AppSource? = nil) { self.url = url; self.depth = depth; self.source = source }
    }

    private let folders: [Folder]
    private let environment: EngineEnvironment
    private let width: Int

    public static func defaultFolders(home: String) -> [Folder] {
        [Folder(url: URL(filePath: "/Applications")),
         Folder(url: URL(filePath: home + "/Applications")),
         Folder(url: URL(filePath: "/Applications/Setapp"), depth: 1, source: .setapp),
         Folder(url: URL(filePath: home + "/Applications/Setapp"), depth: 1, source: .setapp),
         Folder(url: URL(filePath: home + "/Applications/JetBrains Toolbox"), depth: 1),
         Folder(url: URL(filePath: "/System/Applications"), depth: 2, source: .system),
         Folder(url: URL(filePath: "/System/Applications/Utilities"), depth: 1, source: .system)]
    }

    public init(environment: EngineEnvironment, folders: [Folder]? = nil, width: Int = 4) {
        self.environment = environment
        self.folders = folders ?? Self.defaultFolders(home: environment.homePath)
        self.width = width
    }

    // MARK: AppCataloging

    public func scan() -> AsyncStream<AppCatalogEvent> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                let listed = self.list()
                continuation.yield(.listed(listed))
                await self.enrich(listed) { continuation.yield(.updated($0)) }
                continuation.yield(.finished(count: listed.count))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func app(forBundleID id: BundleID) async -> InstalledApp? {
        let folded = id.lowercased()
        return list().first { $0.bundleID == folded }
    }

    /// FSEvents watching lands with the Applications module screens; until then no changes are reported.
    public func changes() -> AsyncStream<[URL]> { AsyncStream { $0.finish() } }

    // MARK: Pass 1: listing

    public func list() -> [InstalledApp] {
        // One row per resolved bundle: a symlink to an app that is listed itself (Homebrew casks, aliases) is folded
        // into the real entry, and the real entry wins when both are seen.
        var byResolved: [String: InstalledApp] = [:]
        var order: [String] = []
        for folder in folders {
            for url in Self.appBundles(in: folder.url, depth: folder.depth) {
                guard let app = Self.basicInfo(url: url, forcedSource: folder.source) else { continue }
                let key = app.resolvedURL.path(percentEncoded: false)
                if let existing = byResolved[key] {
                    // Prefer the entry that is the bundle itself over a symlink to it.
                    if Self.isSymlink(existing.url), !Self.isSymlink(app.url) { byResolved[key] = app }
                } else {
                    byResolved[key] = app
                    order.append(key)
                }
            }
        }
        return order.compactMap { byResolved[$0] }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path(percentEncoded: false), &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    /// `.app` bundles directly in `root` and, with depth 2, in its non-bundle subfolders. Symlinks to apps are listed
    /// as themselves (the link is what the user sees in the folder); packages are never entered.
    static func appBundles(in root: URL, depth: Int) -> [URL] {
        var result: [URL] = []
        guard case .success(let dir) = DirHandle.open(path: root.path(percentEncoded: false), noFollow: false),
              case .success(let entries) = DirectoryLister.list(dir) else { return result }
        for entry in entries where entry.error == 0 {
            let url = root.appending(path: entry.name)
            if entry.name.hasSuffix(".app") {
                if entry.kind == .directory || entry.kind == .symlink { result.append(url) }
            } else if depth > 1, entry.kind == .directory, !entry.name.hasPrefix("."), !entry.isDataless {
                result += appBundles(in: url, depth: depth - 1)
            }
        }
        return result
    }

    static func basicInfo(url: URL, forcedSource: AppSource?) -> InstalledApp? {
        let resolved = url.resolvingSymlinksInPath()
        let infoURL = resolved.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        var st = stat()
        guard lstat(url.path(percentEncoded: false), &st) == 0 else { return nil }
        var infoStat = stat()
        let infoModified: Date? = stat(infoURL.path(percentEncoded: false), &infoStat) == 0
            ? Date(timeIntervalSince1970: Double(infoStat.st_mtimespec.tv_sec)) : nil
        let bundleID = (plist["CFBundleIdentifier"] as? String)?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/ \t\n"))
        let name = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let version = plist["CFBundleShortVersionString"] as? String ?? plist["CFBundleVersion"] as? String
        let executable = plist["CFBundleExecutable"] as? String
        let path = resolved.path(percentEncoded: false)
        let source: AppSource = forcedSource ?? {
            if path.hasPrefix("/System/") { return .system }
            if FileManager.default.fileExists(atPath: path + "/Contents/_MASReceipt/receipt") { return .appStore }
            if FileManager.default.fileExists(atPath: path + "/Wrapper") { return .iOSAppStore }
            if path.contains("/Setapp/") { return .setapp }
            if path.contains("/steamapps/") { return .steam }
            return .direct
        }()
        let removability: Removability = {
            if bundleID == AppPaths.bundleID.lowercased() { return .glintItself }
            if source == .system || path.hasPrefix("/System/") { return .system }
            if st.st_flags & UInt32(SF_RESTRICTED) != 0 { return .system }
            if st.st_uid != getuid() { return .needsAdmin }
            return .removable
        }()
        return InstalledApp(url: url, resolvedURL: resolved, bundleID: bundleID, name: name, version: version,
                            executableName: executable, vendor: nil, source: source, signing: nil,
                            embeddedBundleIDs: [], ownerUID: st.st_uid, removability: removability,
                            lastUsed: nil, lastActivityEstimate: nil, dateAdded: nil, bundleBytes: nil,
                            bundleBytesIsProvisional: true, resourceBytes: nil, resourceBytesIsProvisional: true,
                            cacheKey: AppCacheKey(path: url.path(percentEncoded: false), inode: st.st_ino,
                                                  infoPlistModified: infoModified, bundleVersion: version))
    }

    // MARK: Pass 2: enrichment

    func enrich(_ apps: [InstalledApp], emit: @escaping @Sendable (InstalledApp) -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            func enqueue() {
                guard next < apps.count else { return }
                let app = apps[next]
                next += 1
                group.addTask(priority: .utility) {
                    if Task.isCancelled { return }
                    emit(Self.enriched(app))
                }
            }
            for _ in 0..<min(width, apps.count) { enqueue() }
            for await _ in group { enqueue() }
        }
    }

    static func enriched(_ app: InstalledApp) -> InstalledApp {
        var a = app
        let bundle = app.resolvedURL
        a.signing = signingInfo(bundleURL: bundle)
        if let s = a.signing {
            if s.satisfiesAnchorApple && s.platformIdentifier != nil && a.removability == .removable { a.removability = .system }
            a.vendor = s.leafCertificateSummary.flatMap(vendorName(fromCertificateSummary:))
        }
        if a.vendor == nil, let id = a.bundleID { a.vendor = vendorName(fromBundleID: id) }
        a.embeddedBundleIDs = embeddedBundleIDs(in: bundle)
        a.architecture = MachOArchitectureReader.architecture(ofBundle: bundle, executableName: app.executableName)
        let item = NSMetadataItem(url: app.url)
        a.lastUsed = item?.value(forAttribute: "kMDItemLastUsedDate") as? Date
        a.dateAdded = item?.value(forAttribute: "kMDItemDateAdded") as? Date
        if case .success(let parent) = DirHandle.open(path: bundle.deletingLastPathComponent().path(percentEncoded: false), noFollow: false),
           case .success(let size) = TreeSizer.size(child: bundle.lastPathComponent, of: parent) {
            a.bundleBytes = size.allocatedBytes
            a.bundleBytesIsProvisional = false
        }
        return a
    }

    /// Team, leaf certificate summary, platform identifier, "anchor apple", ad-hoc flag and app groups.
    static func signingInfo(bundleURL: URL) -> CodeSigningInfo? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        guard dict[kSecCodeInfoIdentifier as String] != nil else { return nil }   // unsigned
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
        let platform = (dict[kSecCodeInfoPlatformIdentifier as String] as? NSNumber).map(\.intValue)
        let certFlags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let isAdHoc = certFlags & SecCodeSignatureFlags.adhoc.rawValue != 0
        var leaf: String?
        if let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate], let first = certs.first {
            leaf = SecCertificateCopySubjectSummary(first) as String?
        }
        var anchorApple = false
        var requirement: SecRequirement?
        if SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess, let requirement {
            anchorApple = SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
        }
        var groups: [String] = []
        if let entitlements = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
           let g = entitlements["com.apple.security.application-groups"] as? [String] {
            groups = g
        }
        return CodeSigningInfo(teamID: team, leafCertificateSummary: leaf, platformIdentifier: platform == 0 ? nil : platform,
                               satisfiesAnchorApple: anchorApple, isAdHoc: isAdHoc, appGroups: groups)
    }

    /// "Developer ID Application: Google LLC (EQHXZ8M8AV)" -> "Google LLC"; "Apple Mac OS Application Signing" -> nil.
    static func vendorName(fromCertificateSummary summary: String) -> String? {
        guard let colon = summary.firstIndex(of: ":") else { return nil }
        var rest = summary[summary.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if let paren = rest.lastIndex(of: "("), rest.hasSuffix(")") { rest = rest[..<paren].trimmingCharacters(in: .whitespaces) }
        return rest.isEmpty ? nil : String(rest)
    }

    /// "com.google.chrome" -> "google" (title-cased by the UI).
    static func vendorName(fromBundleID id: String) -> String? {
        let parts = id.split(separator: ".")
        guard parts.count >= 3, parts[0].count <= 4 else { return nil }
        return String(parts[1])
    }

    /// Bundle ids of helpers shipped inside the app: login items, app extensions, XPC services, helpers, nested apps.
    static func embeddedBundleIDs(in bundle: URL) -> [BundleID] {
        let contents = bundle.appending(path: "Contents")
        let places = ["Library/LoginItems", "PlugIns", "XPCServices", "Helpers", "MacOS", "Frameworks"]
        var ids: [BundleID] = []
        for place in places {
            let dir = contents.appending(path: place)
            guard case .success(let handle) = DirHandle.open(path: dir.path(percentEncoded: false), noFollow: false),
                  case .success(let entries) = DirectoryLister.list(handle) else { continue }
            for entry in entries where entry.kind == .directory {
                let child = dir.appending(path: entry.name)
                let ext = (entry.name as NSString).pathExtension
                if ["app", "appex", "xpc"].contains(ext) {
                    if let id = bundleIdentifier(at: child) { ids.append(id) }
                } else if ext == "framework" {
                    // Frameworks may carry XPC services under Versions/*/XPCServices.
                    let versions = child.appending(path: "Versions")
                    if case .success(let vh) = DirHandle.open(path: versions.path(percentEncoded: false), noFollow: false),
                       case .success(let vs) = DirectoryLister.list(vh) {
                        for v in vs where v.kind == .directory {
                            let xpc = versions.appending(path: v.name).appending(path: "XPCServices")
                            if case .success(let xh) = DirHandle.open(path: xpc.path(percentEncoded: false), noFollow: false),
                               case .success(let xs) = DirectoryLister.list(xh) {
                                for x in xs where x.name.hasSuffix(".xpc") {
                                    if let id = bundleIdentifier(at: xpc.appending(path: x.name)) { ids.append(id) }
                                }
                            }
                        }
                    }
                }
            }
        }
        return Array(Set(ids)).sorted()
    }

    static func bundleIdentifier(at bundle: URL) -> BundleID? {
        let info = bundle.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = plist["CFBundleIdentifier"] as? String else { return nil }
        return id.lowercased()
    }
}
