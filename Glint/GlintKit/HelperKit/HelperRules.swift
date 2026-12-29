// GlintHelperKit · HelperRules: the allow-list every request is checked against, in the app before sending and in
// the daemon before acting. Pure functions over paths and labels; the file system is consulted only through the
// `Probe` the caller passes (lstat + flags), so tests run the same rules over a fixture.
import Foundation

public enum HelperRules {
    public struct Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        public var reason: String
        public init(_ reason: String) { self.reason = reason }
        public var description: String { reason }
    }

    public static let launchdFolders = ["/Library/LaunchAgents", "/Library/LaunchDaemons"]
    public static let privilegedHelperFolder = "/Library/PrivilegedHelperTools"
    public static let systemCacheRoots = ["/Library/Caches"]
    public static let systemLogRoots = ["/Library/Logs", "/private/var/log", "/private/var/log/asl"]
    public static let listableRoots = systemCacheRoots + systemLogRoots

    /// Labels and programs the helper never touches, whatever the app asks (SYNTHESIS §7: rules shipped in source).
    public static let protectedLabelPrefixes = [
        "com.apple.", "com.jaewoolee.Glint",
        "com.crowdstrike.", "com.sentinelone.", "com.jamf.", "com.jamfsoftware.", "com.microsoft.wdav", "com.sophos.",
        "com.kandji.", "com.addigy.", "com.fleetdm.", "com.mosyle.", "com.hexnode.",
        "com.paloaltonetworks.", "com.cisco.anyconnect", "com.cisco.secureclient", "com.tailscale", "com.zscaler.",
        "net.openvpn.", "com.wireguard.", "com.expressvpn.", "com.nordvpn.",
    ]
    public static let protectedProgramPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/", "/Library/Apple/"]

    /// What the rules need from the file system for one path.
    public struct Probe: Sendable, Equatable {
        public var exists: Bool
        public var isSymlink: Bool
        public var isDirectory: Bool
        public var inode: UInt64
        public var ownerUID: UInt32
        public var isRestricted: Bool

        public init(exists: Bool, isSymlink: Bool = false, isDirectory: Bool = false, inode: UInt64 = 0, ownerUID: UInt32 = 0,
                    isRestricted: Bool = false) {
            self.exists = exists
            self.isSymlink = isSymlink
            self.isDirectory = isDirectory
            self.inode = inode
            self.ownerUID = ownerUID
            self.isRestricted = isRestricted
        }
    }

    public static func normalized(_ path: String) -> String {
        var p = path
        if p.hasPrefix("/var/") { p = "/private" + p }
        if p.hasPrefix("/tmp/") { p = "/private" + p }
        if p.hasPrefix("/etc/") { p = "/private" + p }
        return p
    }

    public static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    static func isWellFormed(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.contains("\0") else { return false }
        let parts = components(path)
        return !parts.isEmpty && !parts.contains(".") && !parts.contains("..")
    }

    static func parent(_ path: String) -> String { "/" + components(path).dropLast().joined(separator: "/") }

    /// The static part of the check: does the path belong to its kind's allow-list at all?
    public static func check(_ item: HelperPath) -> Refusal? {
        let path = normalized(item.path)
        guard isWellFormed(path) else { return Refusal("malformed path") }
        let parts = components(path)
        switch item.kind {
        case .appBundle:
            guard path.hasSuffix(".app"), parts.count <= 3, parts.first == "Applications" else { return Refusal("not an app in /Applications") }
        case .launchdPlist:
            guard path.hasSuffix(".plist"), launchdFolders.contains(parent(path)) else { return Refusal("not a launchd plist in /Library") }
            if let label = plistLabelGuess(path), isProtectedLabel(label) { return Refusal(HelperReason.protectedLabel) }
        case .privilegedHelper:
            guard parent(path) == privilegedHelperFolder, parts.count == 3 else { return Refusal("not a privileged helper tool") }
            if isProtectedLabel(parts[2]) { return Refusal(HelperReason.protectedLabel) }
        case .systemCacheEntry:
            guard systemCacheRoots.contains(parent(path)) else { return Refusal("not a system cache entry") }
        case .systemLogEntry:
            guard systemLogRoots.contains(parent(path)) else { return Refusal("not a system log entry") }
            if parts.last == "asl" || parts.last == "DiagnosticReports" { return Refusal("a log root, not an entry") }
        }
        if parts.last?.hasPrefix(".") == true { return Refusal("hidden entry") }
        return nil
    }

    /// The dynamic part: the item as it is now must be the item the app saw.
    public static func check(_ item: HelperPath, probe: Probe) -> Refusal? {
        if let refusal = check(item) { return refusal }
        guard probe.exists else { return Refusal(HelperReason.vanished) }
        if probe.isSymlink { return Refusal(HelperReason.symbolicLink) }
        if probe.isRestricted { return Refusal(HelperReason.sipProtected) }
        if probe.inode != item.inode { return Refusal(HelperReason.changedSinceScan) }
        switch item.kind {
        case .appBundle: if !probe.isDirectory { return Refusal(HelperReason.notABundle) }
        case .launchdPlist, .privilegedHelper: if probe.isDirectory { return Refusal(HelperReason.notAFile) }
        case .systemCacheEntry, .systemLogEntry: break
        }
        return nil
    }

    public static func checkRemove(_ item: HelperPath) -> Refusal? {
        switch item.kind {
        case .systemCacheEntry, .systemLogEntry: return nil
        case .appBundle, .launchdPlist, .privilegedHelper: return Refusal("only the Trash for \(item.kind.rawValue)")
        }
    }

    public static func checkTrash(_ item: HelperPath) -> Refusal? {
        switch item.kind {
        case .appBundle, .launchdPlist, .privilegedHelper: return nil
        case .systemCacheEntry, .systemLogEntry: return Refusal("regenerable items are removed, not trashed")
        }
    }

    /// The single files of root's folders. `trash` never changes their owner, and `restore` puts one back only while
    /// it is still root's alone.
    public static let singleFileKinds: Set<HelperPathKind> = [.launchdPlist, .privilegedHelper]

    /// The static part of a restore: the original path is one `trash` takes, and the trashed path is a direct,
    /// visible child of that user's Trash carrying the original's extension.
    public static func checkRestore(_ item: HelperPath, trashedPath: String, ownerUID: UInt32, trashPath: String) -> Refusal? {
        if let refusal = checkTrash(item) ?? check(item) ?? checkTrashDestination(trashPath, ownerUID: ownerUID) { return refusal }
        let trashed = normalized(trashedPath)
        guard isWellFormed(trashed), parent(trashed) == normalized(trashPath) else { return Refusal("not in the user's Trash") }
        guard let name = components(trashed).last, !name.hasPrefix("."),
              (name as NSString).pathExtension == (item.path as NSString).pathExtension else {
            return Refusal("not the trashed item")
        }
        return nil
    }

    /// The dynamic part: the trashed item is the one the scan saw, nothing is at the original path, and the folder
    /// it goes back into is still a real folder.
    public static func checkRestore(_ item: HelperPath, trashed: Probe, original: Probe, parent: Probe) -> Refusal? {
        guard trashed.exists else { return Refusal(HelperReason.vanished) }
        if trashed.isSymlink { return Refusal(HelperReason.symbolicLink) }
        if trashed.isRestricted { return Refusal(HelperReason.sipProtected) }
        if trashed.inode != item.inode { return Refusal(HelperReason.changedSinceScan) }
        let isBundle = item.kind == .appBundle
        if isBundle != trashed.isDirectory { return Refusal(isBundle ? HelperReason.notABundle : HelperReason.notAFile) }
        if original.exists { return Refusal(HelperReason.destinationExists) }
        guard parent.exists, parent.isDirectory, !parent.isSymlink else { return Refusal(HelperReason.destinationFolderMissing) }
        return nil
    }

    public static func checkLaunchd(action: HelperLaunchdAction, label: String, plistPath: String) -> Refusal? {
        let path = normalized(plistPath)
        guard isWellFormed(path), path.hasSuffix(".plist"), parent(path) == "/Library/LaunchDaemons" else {
            return Refusal("only /Library/LaunchDaemons jobs")
        }
        guard isWellFormedLabel(label) else { return Refusal("malformed label") }
        if isProtectedLabel(label) { return Refusal(HelperReason.protectedLabel) }
        guard let guessed = plistLabelGuess(path), guessed == label else { return Refusal("label does not match the plist name") }
        _ = action
        return nil
    }

    public static func checkReindex(volumePath: String) -> Refusal? {
        volumePath == "/" ? nil : Refusal("only the start-up volume")
    }

    public static func checkList(directory: String) -> Refusal? {
        listableRoots.contains(normalized(directory)) ? nil : Refusal("not a listable root")
    }

    public static func checkTrashDestination(_ trashPath: String, ownerUID: UInt32) -> Refusal? {
        let path = normalized(trashPath)
        guard isWellFormed(path), components(path).count == 3, components(path).first == "Users", path.hasSuffix("/.Trash"),
              ownerUID >= 500 else { return Refusal("not a user's Trash") }
        return nil
    }

    public static func isProtectedLabel(_ label: String) -> Bool {
        let lower = label.lowercased()
        return protectedLabelPrefixes.contains { lower.hasPrefix($0.lowercased()) }
    }

    public static func isProtectedProgram(_ program: String) -> Bool {
        protectedProgramPrefixes.contains { program.hasPrefix($0) }
    }

    static func isWellFormedLabel(_ label: String) -> Bool {
        !label.isEmpty && label.count <= 200 && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }
    }

    /// "/Library/LaunchDaemons/com.foo.bar.plist" → "com.foo.bar".
    static func plistLabelGuess(_ path: String) -> String? {
        guard let name = components(path).last, name.hasSuffix(".plist") else { return nil }
        return String(name.dropLast(".plist".count))
    }
}
