// GlintCore engine · LeftoverFinder: files whose app is gone.
//
// An orphan id is a reverse-DNS name found in the user's Library (containers, preferences, caches, support
// folders, saved state, launch agents ...) that no installed app claims on a dot boundary in either direction, that
// LaunchServices / Spotlight cannot resolve to an app, that the catalog has not seen for 30 days, and that is not
// Apple's or a shared runtime's. Child ids fold into their parent ("com.x.app.helper" under "com.x.app"), and the
// group's files come from the bundle-id channels only: a leftover is never matched by a name.
import Foundation

public enum LeftoverFinder {
    public static let locations: Set<LibraryLocation> = [.containers, .groupContainers, .preferences, .byHostPreferences,
                                                         .appSupport, .caches, .httpStorages, .webKit, .savedState, .logs,
                                                         .applicationScripts, .cookies, .userLaunchAgents, .recentDocuments]
    public static let recentlySeen: TimeInterval = 30 * 86_400

    public static func find(index: LibraryIndex, classifier: ResourceClassifier, ignore: IgnoreMatcher,
                            lastSeen: [BundleID: Date], now: Date,
                            appExists: @Sendable (BundleID) async -> Bool,
                            containerOwnerID: @Sendable (IndexEntry) -> BundleID? = { _ in nil }) async -> [LeftoverGroup] {
        let table = classifier.table
        // launchd plists: owned when a plist names an installed id or starts a program inside an installed bundle;
        // only a job whose program is gone (or an empty plist) can be a leftover.
        let bundlePaths = classifier.catalog.map { ResourceClassifier.path(of: $0.resolvedURL) + "/" }
        var ownedPlists: Set<String> = []
        var orphanPlists: Set<String> = []
        for job in index.launchdJobs {
            let path = ResourceClassifier.path(of: job.plistURL)
            let claimed = job.associatedBundleIDs.contains { table.byID[$0.lowercased()] != nil }
                || [job.program, job.firstArgument].contains { p in p.map { p in bundlePaths.contains { EngineEnvironment.normalized(p).hasPrefix($0) } } ?? false }
            if claimed { ownedPlists.insert(path) }
            else if job.programExists == false || job.isPlaceholder { orphanPlists.insert(path) }
        }
        // 1. Candidate owner ids with the spelling of the first entry that produced them.
        var spelling: [String: String] = [:]
        var strengthHints: [String: Set<LibraryLocation>] = [:]
        for entry in index.entries where locations.contains(entry.location) {
            if entry.location == .userLaunchAgents {
                let path = ResourceClassifier.path(of: entry.url)
                guard orphanPlists.contains(path), !ownedPlists.contains(path) else { continue }
            }
            var normalized = ResourceMatching.normalizedName(entry.name)
            var original = entry.name
            // Group ids also name folders in Application Scripts, HTTPStorages and the like, not only Group
            // Containers: anything behind a group marker is judged by the id behind it.
            if entry.location == .groupContainers || ResourceMatching.hasGroupMarker(normalized) {
                // Owned when any installed app's entitlements claim the group, when its team is installed, or when the
                // id behind the group marker belongs to an installed app ("group.ai.perplexity.mac" -> Perplexity).
                if table.groupApps[normalized] != nil { continue }
                if let team = ResourceMatching.teamPrefix(entry.name), table.teamApps[team] != nil { continue }
                let bare = ResourceMatching.bareGroupID(entry.name)
                if table.claimant(ofName: bare) != nil || table.isPrefixOfAnyID(bare) { continue }
                normalized = bare
                original = String((ResourceMatching.teamStripped(entry.name) ?? entry.name).drop(while: { $0 != "." }).dropFirst())
                if original.isEmpty { original = bare }
            }
            guard ResourceMatching.isReverseDNS(normalized), !ResourceMatching.isProtectedNamespace(entry.name),
                  !ResourceMatching.isProtectedNamespace(normalized) else { continue }
            if table.claimant(ofName: normalized) != nil || table.isPrefixOfAnyID(normalized) { continue }
            if entry.location == .containers, let owner = containerOwnerID(entry), table.claimant(ofName: owner) != nil { continue }
            if spelling[normalized] == nil { spelling[normalized] = original }
            strengthHints[normalized, default: []].insert(entry.location)
        }
        for job in index.launchdJobs where orphanPlists.contains(ResourceClassifier.path(of: job.plistURL)) {
            let label = job.label.lowercased()
            guard ResourceMatching.isReverseDNS(label), !ResourceMatching.isProtectedNamespace(label),
                  table.claimant(ofName: label) == nil, !table.isPrefixOfAnyID(label) else { continue }
            if spelling[label] == nil { spelling[label] = job.label }
            strengthHints[label, default: []].insert(.userLaunchAgents)
        }

        // 2. Fold child ids into the shortest candidate that is their dot-prefix; candidates that only share a prefix
        //    of three or more tokens ("com.amplitude.storage.<a>", "com.amplitude.storage.<b>") fold into that prefix.
        let ids = spelling.keys.sorted { $0.count < $1.count || ($0.count == $1.count && $0 < $1) }
        var owner: [String: String] = [:]
        for id in ids {
            owner[id] = ids.first { $0.count < id.count && id.hasPrefix($0 + ".") }.map { owner[$0] ?? $0 } ?? id
        }
        for id in ids where owner[id] == id {
            for other in ids where other != id && owner[other] == other && other != owner[id] {
                guard let shared = ResourceMatching.sharedPrefix(id, other), shared != id, shared != other else { continue }
                let members = ids.filter { owner[$0] == id || owner[$0] == other }
                for m in members { owner[m] = shared }
                if spelling[shared] == nil { spelling[shared] = shared }
                break
            }
        }
        let owners = Set(owner.values).sorted()

        // 3. Keep the ids nobody can still own.
        let liveReceipts = index.receipts.receipts.filter(\.isLive).map { r in
            ResourceMatching.normalizedName(r.id.hasSuffix(".pkg") ? String(r.id.dropLast(4)) : r.id)
        }
        var groups: [LeftoverGroup] = []
        for ownerID in owners {
            if Task.isCancelled { return groups }
            if ignore.isIgnored(bundleID: ownerID) { continue }
            if let seen = lastSeen[ownerID], now.timeIntervalSince(seen) < recentlySeen { continue }
            // A live package receipt in the same family ("io.macfuse.installer.components.core" for
            // "io.macfuse.app") means the software is installed, just not as an app bundle the catalog lists.
            if liveReceipts.contains(where: { $0 == ownerID || $0.hasPrefix(ownerID + ".") || ownerID.hasPrefix($0 + ".") || ResourceMatching.sharedPrefix($0, ownerID) != nil || sharesVendor($0, ownerID) }) { continue }
            if await appExists(ownerID) { continue }
            let hints = owner.filter { $0.value == ownerID }.keys.reduce(into: Set<LibraryLocation>()) { $0.formUnion(strengthHints[$1] ?? []) }
            let vendorSibling = (ResourceMatching.vendorPrefix(of: ownerID).map { table.vendorApps[$0]?.isEmpty == false } ?? false)
                || (ResourceMatching.vendorWord(of: ownerID).map { table.vendorWordApps[$0]?.isEmpty == false } ?? false)
            // Preferences alone (or caches, agents, logs) never make a strong trace; a vendor's updater or helper next
            // to one of its installed apps leaves exactly those, and that is the vendor's business, not a leftover.
            let strongTrace = hints.contains(.containers) || hints.contains(.appSupport)
            if vendorSibling, !strongTrace { continue }
            let resources = classifier.resources(forOrphan: ownerID, entries: index.entries, launchdJobs: index.launchdJobs)
            guard !resources.isEmpty else { continue }
            let strength: LeftoverStrength
            if strongTrace {
                strength = vendorSibling ? .medium : .strong
            } else if hints.contains(.caches) || hints.contains(.httpStorages) || hints.contains(.logs) {
                strength = .medium
            } else {
                strength = .weak
            }
            groups.append(LeftoverGroup(id: ownerID,
                                        displayName: ResourceMatching.displayName(forOrphanID: ownerID, originalName: spelling[ownerID]),
                                        strength: strength, resources: resources,
                                        totalBytes: resources.reduce(0) { $0 + ($1.bytes ?? 0) },
                                        regenerableBytes: resources.filter(\.kind.isRegenerable).reduce(0) { $0 + ($1.bytes ?? 0) }))
        }
        return groups
    }

    /// Two ids of one vendor family: same first two tokens ("io.macfuse.app" / "io.macfuse.installer.x").
    static func sharesVendor(_ a: String, _ b: String) -> Bool {
        let pa = a.split(separator: "."), pb = b.split(separator: ".")
        return pa.count >= 2 && pb.count >= 2 && pa[0] == pb[0] && pa[1] == pb[1]
    }

    /// Recomputes the byte totals after `ResourceFinding.sizes` filled the resources in.
    public static func withSizes(_ group: LeftoverGroup, sizes: [LocationKey: ByteCount]) -> LeftoverGroup {
        var g = group
        g.resources = g.resources.map { r in
            var r = r
            if let b = sizes[r.id] { r.bytes = b }
            return r
        }
        g.totalBytes = g.resources.reduce(0) { $0 + ($1.bytes ?? 0) }
        g.regenerableBytes = g.resources.filter(\.kind.isRegenerable).reduce(0) { $0 + ($1.bytes ?? 0) }
        return g
    }
}
