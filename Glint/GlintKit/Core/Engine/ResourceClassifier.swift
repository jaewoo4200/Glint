// GlintCore engine · ResourceClassifier: turns index entries, launchd jobs and receipts into an app's AppResources.
//
// Pure except for two injected closures (the deny-list verdict and a child listing), so the live finder, the
// leftover finder and GlintFakes classify with the same code. Rules, in order of confidence:
//   - bundle-id channels on dot boundaries (own id, embedded ids, children of either), the only channels used at
//     the top of ~/Library, in Containers and for orphans;
//   - app-group and team-id prefixes in Group Containers (shared claimants lower the score);
//   - a folder named exactly like the app in Application Support / Caches / Logs, directly or inside a vendor folder;
//   - crash reports whose process name is the app's; dotfiles named like the executable (never preselected);
//   - launchd jobs by AssociatedBundleIdentifiers, a Program inside the bundle, or a label on an id boundary;
//   - package receipts by id, with their unchanged payload files.
// Entries ignored by the user are dropped; entries holding a protected or ignored path keep a `refusal`.
import Darwin
import Foundation

/// What the classifier needs from the safety policy and the file system.
public struct ResourceGuard: Sendable {
    public var uid: UInt32
    /// The deny-list verdict for a path that would otherwise be offered (nil: fine).
    public var refusal: @Sendable (_ path: String, _ isDirectory: Bool) -> Refusal?
    /// Children of a directory entry (vendor folders are opened one level), names and kinds only.
    public var children: @Sendable (_ entry: IndexEntry) -> [IndexEntry]
    /// mtime of a receipt payload file, nil when it is gone or not a regular file.
    public var fileModified: @Sendable (_ path: String) -> Date?

    public init(uid: UInt32, refusal: @escaping @Sendable (String, Bool) -> Refusal?,
                children: @escaping @Sendable (IndexEntry) -> [IndexEntry],
                fileModified: @escaping @Sendable (String) -> Date?) {
        self.uid = uid
        self.refusal = refusal
        self.children = children
        self.fileModified = fileModified
    }
}

public struct ResourceClassifier: Sendable {
    public let catalog: [InstalledApp]
    public let table: ResourceMatching.ClaimTable
    public let ignore: IgnoreMatcher
    public let access: [LibraryLocation: RootAccess]
    public let guardian: ResourceGuard

    public init(catalog: [InstalledApp], access: [LibraryLocation: RootAccess], ignore: IgnoreMatcher,
                guardian: ResourceGuard) {
        self.catalog = catalog
        table = ResourceMatching.ClaimTable(catalog: catalog)
        self.ignore = ignore
        self.access = access
        self.guardian = guardian
    }

    /// Locations where a folder named like the app (or the vendor) is accepted.
    public static let nameLocations: Set<LibraryLocation> = [.appSupport, .localAppSupport, .caches, .localCaches,
                                                             .logs, .localLogs]
    static let crashLocations: Set<LibraryLocation> = [.diagnosticReports, .crashReporter]
    static let dotLocations: Set<LibraryLocation> = [.dotfiles, .dotConfig]
    /// Report-only locations are not searched in v1 (system / kernel extensions have their own removal paths), and
    /// receipt files come only through the receipt index (pkgReceiptFile), never as plain entries.
    static let skippedLocations: Set<LibraryLocation> = [.kernelExtensions, .systemExtensions, .receipts]

    // MARK: Installed apps

    /// The app's resources, bundle first, in index order. A system app yields only its (refused) bundle.
    public func resources(for app: InstalledApp, entries: [IndexEntry], launchdJobs: [LaunchdJob],
                          receipts: PkgReceiptIndex) -> [AppResource] {
        var out: [AppResource] = [bundleResource(app)]
        guard app.removability != .system, app.removability != .glintItself else { return out }
        let ids = Set(([app.bundleID] + app.embeddedBundleIDs).compactMap { $0?.lowercased() })
        let names = ResourceMatching.displayNames(of: app)
        let vendorNames = vendorFolderNames(of: app)
        // No vendor-prefix channel for Apple's or a shared runtime's namespace: Xcode must not be offered every
        // com.apple.* file (uninstaller review B1/M4).
        let vendorPrefix = app.bundleID.flatMap(ResourceMatching.vendorPrefix(of:))
            .flatMap { ResourceMatching.isProtectedNamespace($0) ? nil : $0 }
        var claimedDirectories: [String] = []
        // launchd jobs first: what a plist says (AssociatedBundleIdentifiers, Program) beats its file name.
        out += launchdResources(ids: ids, bundlePath: Self.path(of: app.resolvedURL), jobs: launchdJobs)
        let claimedByJobs = Set(out.map(\.id))

        for entry in entries where !Self.skippedLocations.contains(entry.location) {
            if claimedByJobs.contains(Self.path(of: entry.url)) { continue }
            let normalized = ResourceMatching.normalizedName(entry.name)
            var match: (rule: MatchRule, detail: String, shared: [BundleID], kind: ResourceKind?)?

            if let (claimant, exact) = table.claimant(ofName: normalized) {
                guard claimant.appID == app.id else { continue }   // longest id wins: someone else's
                let rule: MatchRule = exact ? (claimant.isEmbedded ? .embeddedBundleID : .exactBundleID) : .childOfBundleID
                match = (rule, claimant.id, [], nil)
            } else if entry.location == .groupContainers || ResourceMatching.hasGroupMarker(normalized) {
                // An app group (Group Containers, Application Scripts, HTTPStorages ...): the entitlement decides,
                // else the id behind the group marker.
                if let m = groupMatch(entry: entry, normalized: normalized, app: app) {
                    match = m
                } else if ResourceMatching.hasGroupMarker(normalized),
                          let (claimant, exact) = table.claimant(ofName: ResourceMatching.bareGroupID(entry.name)) {
                    guard claimant.appID == app.id else { continue }
                    match = (exact ? .childOfBundleID : .childOfBundleID, claimant.id, [], nil)
                }
            } else if Self.nameLocations.contains(entry.location), entry.isDirectory {
                if names.contains(entry.name.lowercased()) {
                    let others = (table.nameApps[entry.name.lowercased()] ?? []).filter { $0 != app.id }
                    match = others.isEmpty ? (.appNameFolder, entry.name, [], nil)
                        : (.sharedOrWeakName, entry.name, others.compactMap(bundleID(ofAppID:)), nil)
                } else if vendorNames.contains(entry.name.lowercased()) {
                    // Inside the vendor folder: a folder named like the app (with or without the vendor's word in
                    // front, "Google/Chrome"), else the vendor folder itself (weak).
                    let vendorWord = entry.name.lowercased() + " "
                    let innerNames = names.union(names.compactMap { $0.hasPrefix(vendorWord) ? String($0.dropFirst(vendorWord.count)) : nil })
                    let inner = guardian.children(entry).filter { $0.isDirectory && innerNames.contains($0.name.lowercased()) }
                    if let child = inner.first {
                        if let r = resource(entry: child, kind: kind(for: child), rule: .vendorFolderAppName,
                                            detail: entry.name + "/" + child.name, shared: [], claimedID: nil) {
                            out.append(r)
                            claimedDirectories.append(r.id)
                        }
                        continue
                    }
                    let siblings = vendorPrefix.flatMap { table.vendorApps[$0] }?.filter { $0 != app.id } ?? []
                    match = (.vendorFolder, entry.name, siblings.compactMap(bundleID(ofAppID:)), nil)
                }
            } else if Self.crashLocations.contains(entry.location), !entry.isDirectory,
                      let process = ResourceMatching.crashReportProcessName(entry.name), names.contains(process) {
                match = (.appNameFolder, "crash report · " + process, [], .crashReport)
            } else if Self.dotLocations.contains(entry.location) {
                let bare = entry.location == .dotfiles ? String(entry.name.dropFirst()) : entry.name
                guard entry.location != .dotfiles || entry.name.hasPrefix("."), names.contains(bare.lowercased()) else { continue }
                match = (.sharedOrWeakName, entry.name, [], .dotfile)
            }
            if match == nil, let vendorPrefix, entry.location != .containers, entry.location != .groupContainers,
               normalized.hasPrefix(vendorPrefix + "."), ResourceMatching.isReverseDNS(normalized) {
                let siblings = (table.vendorApps[vendorPrefix] ?? []).filter { $0 != app.id }
                match = (.vendorPrefix, vendorPrefix, siblings.compactMap(bundleID(ofAppID:)), nil)
            }
            guard let match else { continue }
            if let r = resource(entry: entry, kind: match.kind ?? kind(for: entry), rule: match.rule, detail: match.detail,
                                shared: match.shared, claimedID: ids.contains(normalized) ? normalized : nil) {
                out.append(r)
                if entry.isDirectory { claimedDirectories.append(r.id) }
            }
        }
        out += receiptResources(app: app, ids: ids, receipts: receipts, claimedDirectories: claimedDirectories)
        return dedupe(out)
    }

    /// A resource id: the normalized path, never with a trailing "/" (directory URLs carry one).
    static func path(of url: URL) -> String { EngineEnvironment.normalized(url.path(percentEncoded: false)) }

    // MARK: Orphans

    /// Resources of an owner id that no installed app claims: bundle-id channels only, never names.
    public func resources(forOrphan owner: String, entries: [IndexEntry], launchdJobs: [LaunchdJob]) -> [AppResource] {
        var out: [AppResource] = []
        for entry in entries where !Self.skippedLocations.contains(entry.location) {
            let normalized = ResourceMatching.normalizedName(entry.name)
            let stripped = entry.location == .groupContainers || ResourceMatching.hasGroupMarker(normalized)
                ? ResourceMatching.bareGroupID(entry.name) : normalized
            let rule: MatchRule
            if stripped == owner { rule = .exactBundleID }
            else if stripped.hasPrefix(owner + ".") { rule = .childOfBundleID }
            else { continue }
            if let r = resource(entry: entry, kind: kind(for: entry), rule: rule, detail: stripped, shared: [], claimedID: stripped) {
                out.append(r)
            }
        }
        let jobs = launchdJobs.filter { job in
            let label = job.label.lowercased()
            return label == owner || label.hasPrefix(owner + ".")
        }
        for job in jobs {
            let rule: MatchRule = job.label.lowercased() == owner ? .exactBundleID : .childOfBundleID
            out += launchdResources(job, rule: rule, detail: job.label)
        }
        return dedupe(out)
    }

    // MARK: Building one resource

    func bundleResource(_ app: InstalledApp) -> AppResource {
        let path = Self.path(of: app.url)
        let ignored = (app.bundleID.map(ignore.isIgnored(bundleID:)) ?? false) || ignore.isIgnored(path: path)
        let refusal: Refusal? = switch app.removability {
        case .system: .systemApp
        case .glintItself: .ownData
        default: ignored ? .ignoredByUser : nil
        }
        return AppResource(id: path, url: app.url, kind: .bundle, location: nil, score: MatchRule.exactBundleID.baseScore,
                           evidence: [Evidence(rule: .exactBundleID, detail: app.bundleID ?? app.name)], sharedWith: [],
                           needsAdmin: app.removability == .needsAdmin, tccProtected: false, bytes: app.bundleBytes,
                           refusal: refusal)
    }

    func resource(entry: IndexEntry, kind: ResourceKind, rule: MatchRule, detail: String, shared: [BundleID],
                  claimedID: BundleID?) -> AppResource? {
        let path = Self.path(of: entry.url)
        guard let v = verdict(path: path, isDirectory: entry.isDirectory, claimedID: claimedID) else { return nil }
        let location = entry.location
        let needsAdmin = location.needsAdmin || location.domain == .local
            || (entry.ownerUID.map { $0 != guardian.uid } ?? false)
        let tcc = location.requiresFullDiskAccess && access[location] != .readable
        return AppResource(id: path, url: entry.url, kind: kind, location: location, score: rule.baseScore,
                           evidence: [Evidence(rule: rule, detail: detail)], sharedWith: shared, needsAdmin: needsAdmin,
                           tccProtected: tcc, bytes: nil, refusal: v)
    }

    /// `.some(nil)`: fine; `.some(refusal)`: shown but not checkable; `nil`: dropped (ignored by the user).
    func verdict(path: String, isDirectory: Bool, claimedID: BundleID?) -> Refusal?? {
        if ignore.isIgnored(path: path) { return nil }
        if let claimedID, ignore.isIgnored(bundleID: claimedID) { return nil }
        if let r = guardian.refusal(path, isDirectory) { return .some(r) }
        if let d = ignore.ignoredDescendant(of: path) { return .some(.containsIgnored(d)) }
        return .some(nil)
    }

    public func kind(for entry: IndexEntry) -> ResourceKind {
        switch entry.location {
        case .userLibrary, .appSupport, .localAppSupport, .usersShared: .applicationSupport
        case .caches, .localCaches, .darwinUserCache: .caches
        case .darwinUserTemp: .temporaryCache
        case .preferences, .byHostPreferences, .localPreferences: .preferences
        case .savedState: .savedState
        case .containers: .container
        case .groupContainers: .groupContainer
        case .applicationScripts: .applicationScripts
        case .httpStorages: .httpStorage
        case .webKit: .webKit
        case .cookies: .cookies
        case .logs, .localLogs: .logs
        case .diagnosticReports, .crashReporter: .crashReport
        case .recentDocuments: .recentDocuments
        case .userLaunchAgents, .localLaunchAgents: .launchAgent
        case .localLaunchDaemons: .launchDaemon
        case .privilegedHelperTools: .privilegedHelper
        case .userPlugIns, .localPlugIns: .plugIn
        case .kernelExtensions: .kernelExtension
        case .systemExtensions: .systemExtension
        case .dotfiles, .dotConfig: .dotfile
        case .receipts: .pkgReceipt
        }
    }

    // MARK: Group containers

    private func groupMatch(entry: IndexEntry, normalized: String, app: InstalledApp)
        -> (rule: MatchRule, detail: String, shared: [BundleID], kind: ResourceKind?)? {
        guard let signing = app.signing else { return nil }
        let groups = Set(signing.appGroups.map { $0.lowercased() })
        if groups.contains(normalized) {
            let others = (table.groupApps[normalized] ?? []).filter { $0 != app.id }
            return others.isEmpty ? (.appGroupSoleClaimant, entry.name, [], nil)
                : (.appGroupSharedClaimants, entry.name, others.compactMap(bundleID(ofAppID:)), nil)
        }
        guard let team = signing.teamID, let prefix = ResourceMatching.teamPrefix(entry.name), prefix == team,
              table.groupApps[normalized] == nil else { return nil }
        let others = (table.teamApps[team] ?? []).filter { $0 != app.id }
        return others.isEmpty ? (.teamPrefixSoleApp, team, [], nil)
            : (.teamPrefixShared, team, others.compactMap(bundleID(ofAppID:)), nil)
    }

    // MARK: launchd

    private func launchdResources(ids: Set<BundleID>, bundlePath: String, jobs: [LaunchdJob]) -> [AppResource] {
        var out: [AppResource] = []
        for job in jobs {
            let associated = Set(job.associatedBundleIDs.map { $0.lowercased() })
            var rule: MatchRule?
            var detail = job.label
            if !associated.isDisjoint(with: ids) {
                rule = .associatedBundleIdentifiers
            } else if [job.program, job.firstArgument].contains(where: { $0.map { EngineEnvironment.normalized($0).hasPrefix(bundlePath + "/") } ?? false }) {
                rule = .launchdProgramInsideBundle
                detail = job.program ?? job.firstArgument ?? job.label
            } else if let (claimant, exact) = table.claimant(ofName: job.label.lowercased()), ids.contains(claimant.id) {
                rule = exact ? (claimant.isEmbedded ? .embeddedBundleID : .exactBundleID) : .childOfBundleID
            } else {
                let stem = ResourceMatching.normalizedName(job.plistURL.lastPathComponent)
                if let (claimant, exact) = table.claimant(ofName: stem), ids.contains(claimant.id) {
                    rule = exact ? (claimant.isEmbedded ? .embeddedBundleID : .exactBundleID) : .childOfBundleID
                    detail = stem
                }
            }
            guard let rule else { continue }
            out += launchdResources(job, rule: rule, detail: detail)
        }
        return out
    }

    /// The job's plist and, when it starts a privileged helper, that helper too.
    func launchdResources(_ job: LaunchdJob, rule: MatchRule, detail: String) -> [AppResource] {
        let path = Self.path(of: job.plistURL)
        guard let location = Self.launchdLocation(ofPlistPath: path),
              let v = verdict(path: path, isDirectory: false, claimedID: job.label.lowercased()) else { return [] }
        let score = job.isPlaceholder ? min(rule.baseScore, MatchRule.sharedOrWeakName.baseScore) : rule.baseScore
        var out = [AppResource(id: path, url: job.plistURL, kind: job.domain == .system ? .launchDaemon : .launchAgent,
                               location: location, score: score, evidence: [Evidence(rule: rule, detail: detail)],
                               sharedWith: [], needsAdmin: location.needsAdmin, tccProtected: false, bytes: nil,
                               refusal: v)]
        if let program = job.program ?? job.firstArgument, program.hasPrefix("/Library/PrivilegedHelperTools/"),
           job.programExists != false, let helperVerdict = verdict(path: program, isDirectory: false, claimedID: nil) {
            out.append(AppResource(id: program, url: URL(filePath: program), kind: .privilegedHelper,
                                   location: .privilegedHelperTools, score: score,
                                   evidence: [Evidence(rule: rule, detail: job.label)], sharedWith: [], needsAdmin: true,
                                   tccProtected: false, bytes: nil, refusal: helperVerdict))
        }
        return out
    }

    static func launchdLocation(ofPlistPath path: String) -> LibraryLocation? {
        let parent = (path as NSString).deletingLastPathComponent
        if parent.hasSuffix("/Library/LaunchDaemons") { return .localLaunchDaemons }
        if parent == "/Library/LaunchAgents" { return .localLaunchAgents }
        if parent.hasSuffix("/Library/LaunchAgents") { return .userLaunchAgents }
        return nil
    }

    // MARK: Receipts

    private func receiptResources(app: InstalledApp, ids: Set<BundleID>, receipts: PkgReceiptIndex,
                                  claimedDirectories: [String]) -> [AppResource] {
        var out: [AppResource] = []
        let bundlePaths = catalog.map { $0.resolvedURL.path(percentEncoded: false) + "/" }
        for receipt in receipts.receipts where receipt.isLive {
            let stem = ResourceMatching.normalizedName(receipt.id.hasSuffix(".pkg") ? String(receipt.id.dropLast(4)) : receipt.id)
            guard let (claimant, _) = table.claimant(ofName: stem), ids.contains(claimant.id) else { continue }
            let plistPath = LibraryLocation.receipts.paths[0] + "/" + receipt.id + ".plist"
            if let v = verdict(path: plistPath, isDirectory: false, claimedID: nil) {
                out.append(AppResource(id: plistPath, url: URL(filePath: plistPath), kind: .pkgReceipt, location: .receipts,
                                       score: MatchRule.pkgReceiptFile.baseScore,
                                       evidence: [Evidence(rule: .pkgReceiptFile, detail: receipt.id)], sharedWith: [],
                                       needsAdmin: true, tccProtected: false, bytes: nil, refusal: v))
            }
            for leaf in receipt.sampleLeafPaths {
                guard !bundlePaths.contains(where: { leaf.hasPrefix($0) }),
                      !claimedDirectories.contains(where: { leaf.hasPrefix($0 + "/") }),
                      let location = Self.location(containing: leaf),
                      let modified = guardian.fileModified(leaf) else { continue }
                let unchanged = receipt.installDate.map { modified <= $0.addingTimeInterval(3_600) } ?? false
                let detail = unchanged ? receipt.id : receipt.id + " · modified after install"
                let score = unchanged ? MatchRule.pkgReceiptFile.baseScore : MatchRule.sharedOrWeakName.baseScore
                guard let v = verdict(path: leaf, isDirectory: false, claimedID: nil) else { continue }
                out.append(AppResource(id: leaf, url: URL(filePath: leaf), kind: kind(for: IndexEntry(location: location, name: "", url: URL(filePath: leaf), isDirectory: false)),
                                       location: location, score: score, evidence: [Evidence(rule: .pkgReceiptFile, detail: detail)],
                                       sharedWith: [], needsAdmin: location.needsAdmin || location.domain == .local,
                                       tccProtected: false, bytes: nil, refusal: v))
            }
        }
        return out
    }

    /// The LibraryLocation whose root contains `path` (absolute, "~" roots are matched by suffix of the home part).
    static func location(containing path: String) -> LibraryLocation? {
        var best: (LibraryLocation, Int)?
        for location in LibraryLocation.allCases where !location.paths[0].hasPrefix("$") {
            for root in location.paths {
                let needle = root.hasPrefix("~") ? String(root.dropFirst()) : root
                let range: Range<String.Index>?
                if root.hasPrefix("~") {
                    // "/Users/<name>/Library/Caches/..." contains "/Library/Caches/" after the home part.
                    range = path.range(of: needle + "/")
                    guard let r = range, path[..<r.lowerBound].hasPrefix("/Users/"),
                          !path[..<r.lowerBound].dropFirst(7).contains("/") else { continue }
                } else {
                    guard path.hasPrefix(needle + "/") else { continue }
                }
                if best == nil || needle.count > best!.1 { best = (location, needle.count) }
            }
        }
        return best?.0
    }

    // MARK: Helpers

    private func bundleID(ofAppID appID: String) -> BundleID? {
        catalog.first { $0.id == appID }?.bundleID
    }

    private func vendorFolderNames(of app: InstalledApp) -> Set<String> {
        var names: Set<String> = []
        if let prefix = app.bundleID.flatMap(ResourceMatching.vendorPrefix(of:)) {
            names.insert(String(prefix.split(separator: ".")[1]))
        }
        if let vendor = app.vendor?.lowercased(), vendor.count >= 3 {
            names.insert(vendor)
            if let first = vendor.split(separator: " ").first, first.count >= 3 { names.insert(String(first)) }
        }
        names.remove("apple")
        return names
    }

    private func dedupe(_ resources: [AppResource]) -> [AppResource] {
        var seen: Set<String> = []
        return resources.filter { seen.insert($0.id).inserted }
    }
}
