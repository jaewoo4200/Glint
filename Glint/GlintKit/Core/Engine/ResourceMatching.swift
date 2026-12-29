// GlintCore engine · ResourceMatching: the pure rules that tie a file in a Library folder to an installed app.
//
// Two signals only, both on token boundaries: a bundle id (the name equals an id, or extends it after a "."), or
// an app name that equals a folder name exactly. There is no substring matching and no word containment: the
// study of the original app showed both claim other products' files ("com.foo.app" ⊂ "com.foo.apple",
// "Claude" ⊂ "Claude Widget"). Longest id wins, so a helper's own id beats its parent's prefix. Nothing here
// touches the file system; the live finder, the leftover finder and the fakes all run the same table.
import Foundation

public enum ResourceMatching {
    /// An id the catalog ships: the app's own CFBundleIdentifier or one of its embedded helpers' ids.
    public struct Claimant: Sendable, Hashable {
        public var id: BundleID            // lower-cased
        public var appID: String           // InstalledApp.id (the bundle path)
        public var isEmbedded: Bool

        public init(id: BundleID, appID: String, isEmbedded: Bool) {
            self.id = id
            self.appID = appID
            self.isEmbedded = isEmbedded
        }
    }

    /// Every id the catalog claims, looked up by the longest dot-boundary prefix of a name.
    public struct ClaimTable: Sendable {
        public let byID: [BundleID: Claimant]
        /// "com.example" -> app ids that carry that vendor prefix.
        public let vendorApps: [String: [String]]
        /// Vendor word ("jetbrains" for com.jetbrains.x and for jetbrains.py.261) -> app ids, own and embedded ids alike.
        public let vendorWordApps: [String: [String]]
        /// Team id -> app ids signed by that team.
        public let teamApps: [String: [String]]
        /// Lower-cased app group -> app ids whose entitlements claim it.
        public let groupApps: [String: [String]]
        /// Lower-cased app / executable names -> app ids (to tell a shared name from a unique one).
        public let nameApps: [String: [String]]
        private let idsByLength: [BundleID]

        public init(catalog: [InstalledApp]) {
            var byID: [BundleID: Claimant] = [:]
            var vendor: [String: [String]] = [:]
            var vendorWords: [String: [String]] = [:]
            var team: [String: [String]] = [:]
            var group: [String: [String]] = [:]
            var names: [String: [String]] = [:]
            for app in catalog {
                if let id = app.bundleID?.lowercased(), !id.isEmpty {
                    if byID[id] == nil { byID[id] = Claimant(id: id, appID: app.id, isEmbedded: false) }
                    if let prefix = ResourceMatching.vendorPrefix(of: id) { vendor[prefix, default: []].append(app.id) }
                    if let word = ResourceMatching.vendorWord(of: id) { vendorWords[word, default: []].append(app.id) }
                }
                for embedded in app.embeddedBundleIDs {
                    let id = embedded.lowercased()
                    if byID[id] == nil { byID[id] = Claimant(id: id, appID: app.id, isEmbedded: true) }
                    if let word = ResourceMatching.vendorWord(of: id) { vendorWords[word, default: []].append(app.id) }
                }
                if let t = app.signing?.teamID, !t.isEmpty { team[t, default: []].append(app.id) }
                for g in app.signing?.appGroups ?? [] { group[g.lowercased(), default: []].append(app.id) }
                for n in ResourceMatching.displayNames(of: app) { names[n, default: []].append(app.id) }
            }
            self.byID = byID
            vendorApps = vendor.mapValues { Array(Set($0)).sorted() }
            vendorWordApps = vendorWords.mapValues { Array(Set($0)).sorted() }
            teamApps = team.mapValues { Array(Set($0)).sorted() }
            groupApps = group.mapValues { Array(Set($0)).sorted() }
            nameApps = names.mapValues { Array(Set($0)).sorted() }
            idsByLength = byID.keys.sorted { $0.count > $1.count || ($0.count == $1.count && $0 < $1) }
        }

        /// The longest id that `name` (already normalised) equals or extends after a dot.
        public func claimant(ofName name: String) -> (claimant: Claimant, exact: Bool)? {
            if let c = byID[name] { return (c, true) }
            for id in idsByLength where name.count > id.count && name.hasPrefix(id) {
                let boundary = name[name.index(name.startIndex, offsetBy: id.count)]
                if boundary == "." { return (byID[id]!, false) }
            }
            return nil
        }

        /// `name` is a dot-prefix of some installed id ("com.example" for "com.example.studio"): a vendor-level
        /// folder, never a leftover.
        public func isPrefixOfAnyID(_ name: String) -> Bool {
            byID.keys.contains { $0.count > name.count && $0.hasPrefix(name + ".") }
        }
    }

    /// Suffixes a bundle id carries in file names, stripped before matching (lower-case).
    public static let idSuffixes: [String] = [".plist", ".savedstate", ".binarycookies", ".help", ".xml", ".lockfile",
                                              ".sfl3", ".sfl2", ".sfl", ".db", ".db-shm", ".db-wal", ".sqlite", ".sqlite3",
                                              ".sqlite-shm", ".sqlite-wal", ".log", ".json", ".ips"]

    /// Lower-cases and strips one trailing id suffix. Directories keep ".savedState"-style suffixes stripped too
    /// (they are bundles named after the id).
    public static func normalizedName(_ name: String) -> String {
        var n = name.lowercased()
        for suffix in idSuffixes where n.hasSuffix(suffix) && n.count > suffix.count {
            n = String(n.dropLast(suffix.count))
            break
        }
        return n
    }

    /// "com.example.studio" -> "com.example"; nil when the first token is not TLD-like (≤ 4 chars) or there are
    /// fewer than three tokens.
    public static func vendorPrefix(of id: String) -> String? {
        let parts = id.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, (1...4).contains(parts[0].count), !parts[1].isEmpty else { return nil }
        return parts[0] + "." + parts[1]
    }

    /// The vendor's own word: the second token behind a TLD-like first token ("com.jetbrains.idea" -> "jetbrains"),
    /// else the first token when it is longer than a TLD ("jetbrains.py.261" -> "jetbrains"); nil for generic words.
    public static func vendorWord(of id: String) -> String? {
        let parts = id.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        let word = parts[0].count <= 4 ? parts[1] : parts[0]
        guard word.count >= 3, !genericVendorWords.contains(word) else { return nil }
        return word
    }

    static let genericVendorWords: Set<String> = ["apple", "google", "microsoft", "adobe", "app", "apps", "mac", "macos", "io", "dev", "net", "org", "com"]

    /// "group.x", "groups.x", "systemgroup.x" (after an optional team id): the name of an app group.
    public static func hasGroupMarker(_ name: String) -> Bool {
        let n = (teamStripped(name) ?? name).lowercased()
        return ["group.", "groups.", "systemgroup."].contains { n.hasPrefix($0) && n.count > $0.count }
    }

    /// A group container or group-style preference name without its team id and group marker:
    /// "ABCDE12345.group.com.example.shared" / "group.com.example.shared" / "systemgroup.com.apple.x" ->
    /// "com.example.shared" / "com.apple.x". Lower-cased. Names without a marker come back lower-cased and team-stripped.
    public static func bareGroupID(_ name: String) -> String {
        var n = teamStripped(name) ?? name
        n = n.lowercased()
        for marker in ["group.", "groups.", "systemgroup."] where n.hasPrefix(marker) && n.count > marker.count {
            n = String(n.dropFirst(marker.count))
            break
        }
        return n
    }

    /// Looks like a reverse-DNS id: at least three tokens of ASCII letters, digits, "-" or "_", the first one
    /// letters only ("com", "org", "homebrew"). Two-token names ("default.store", "photos.aapbz") are file names.
    public static func isReverseDNS(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, let first = parts.first, first.allSatisfy({ $0.isASCII && $0.isLetter }),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }) else {
            return false
        }
        return true
    }

    /// The longest dot-prefix two ids share, when it has at least three tokens ("com.amplitude.storage" for two
    /// SDK storage files); nil otherwise.
    public static func sharedPrefix(_ a: String, _ b: String) -> String? {
        let pa = a.split(separator: "."), pb = b.split(separator: ".")
        var n = 0
        while n < min(pa.count, pb.count), pa[n] == pb[n] { n += 1 }
        return n >= 3 ? pa.prefix(n).joined(separator: ".") : nil
    }

    /// Apple's own ids and the shared runtimes nobody uninstalls: never a leftover, never matched for a vendor app.
    public static let protectedNamespaces: [String] = ["com.apple", "group.com.apple", "org.python", "com.oracle", "net.java",
                                                       "org.gnu", "com.sun", "org.swift", "org.cups"]

    public static func isProtectedNamespace(_ id: String) -> Bool {
        let n = id.lowercased()
        if protectedNamespaces.contains(where: { n == $0 || n.hasPrefix($0 + ".") }) { return true }
        // "<TEAM>.groups.com.apple.podcasts", "systemgroup.com.apple.icloud.x": the same namespaces behind a team id
        // and a group marker.
        let bare = bareGroupID(id)
        return bare != n && protectedNamespaces.contains { bare == $0 || bare.hasPrefix($0 + ".") }
    }

    /// A group container name "ABCDE12345.group.com.example.shared" -> "group.com.example.shared"; nil when there is
    /// no team-id prefix (ten upper-case letters or digits).
    public static func teamStripped(_ name: String) -> String? {
        guard let dot = name.firstIndex(of: "."), name.distance(from: name.startIndex, to: dot) == 10 else { return nil }
        let team = name[..<dot]
        guard team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return nil }
        return String(name[name.index(after: dot)...])
    }

    /// The team id in front of a group container name, if any.
    public static func teamPrefix(_ name: String) -> String? {
        guard teamStripped(name) != nil, let dot = name.firstIndex(of: ".") else { return nil }
        return String(name[..<dot])
    }

    /// Tokens that end helper / component ids: stripped when deriving a display name.
    public static let genericTokens: Set<String> = ["helper", "agent", "daemon", "updater", "update", "preferences",
                                                    "preference", "plist", "app", "mac", "macos", "osx", "desktop",
                                                    "client", "service", "launcher", "installer", "pkg", "web",
                                                    "renderer", "extension", "xpc", "login", "loginitem", "monitor"]

    /// A readable owner label for an orphan id: the last non-generic token, in the spelling the file had.
    public static func displayName(forOrphanID id: String, originalName: String?) -> String {
        let source = originalName.map(normalizedCase) ?? id
        var tokens = source.split(separator: ".").map(String.init)
        while let last = tokens.last, tokens.count > 1, genericTokens.contains(last.lowercased()) { tokens.removeLast() }
        guard let last = tokens.last, tokens.count >= 2 else { return id }
        return last
    }

    private static func normalizedCase(_ name: String) -> String {
        var n = name
        for suffix in idSuffixes where n.lowercased().hasSuffix(suffix) && n.count > suffix.count {
            n = String(n.dropLast(suffix.count))
            break
        }
        return n
    }

    /// Lower-cased name forms of an app used for folder-name matching: display name, bundle name stem, executable.
    public static func displayNames(of app: InstalledApp) -> Set<String> {
        var names: Set<String> = [app.name.lowercased()]
        let stem = app.url.deletingPathExtension().lastPathComponent.lowercased()
        if !stem.isEmpty { names.insert(stem) }
        if let exec = app.executableName?.lowercased(), !exec.isEmpty { names.insert(exec) }
        return names.filter { $0.count >= 3 }
    }

    /// Crash report file names start with the process name and a separator: "Slack-2026-10-12-091233.ips",
    /// "Code Helper_2024-01-01.crash". Returns the name part before the first "-"/"_" that is followed by a digit.
    public static func crashReportProcessName(_ fileName: String) -> String? {
        let stem = (fileName as NSString).deletingPathExtension
        var best: String?
        for (i, ch) in stem.enumerated() where ch == "-" || ch == "_" {
            let next = stem.index(stem.startIndex, offsetBy: i + 1)
            if next < stem.endIndex, stem[next].isNumber {
                best = String(stem[..<stem.index(stem.startIndex, offsetBy: i)])
                break
            }
        }
        return best.map { $0.lowercased() }
    }
}
