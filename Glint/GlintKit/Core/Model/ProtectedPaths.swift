// GlintCore model · ProtectedPaths: the hard deny list, data rather than logic.
import Foundation

extension ProtectedPath {
    /// Hard deny list. Data, not logic: the policy applies it.
    public static func defaults(home h: String) -> [ProtectedPath] {
        let sys: [String] = ["/System", "/usr", "/bin", "/sbin", "/private/var/db", "/private/var/vm",
                             "/private/etc", "/Library/Apple", "/System/Volumes", "/cores"]
        let userExact: [String] = ["/", "/Applications", "/Library", "/Users", "/Volumes", h,
                                   "\(h)/Desktop", "\(h)/Documents", "\(h)/Downloads", "\(h)/Pictures",
                                   "\(h)/Movies", "\(h)/Music", "\(h)/Applications", "\(h)/Library",
                                   "\(h)/Library/Caches", "\(h)/Library/Logs", "\(h)/.Trash",
                                   "\(h)/Library/Application Support", "\(h)/Library/Preferences",
                                   "\(h)/Library/Containers", "\(h)/Library/Group Containers",
                                   "\(h)/Library/LaunchAgents", "\(h)/Library/Developer", "\(h)/Library/Cookies"]
        // Apple data stores and credentials.
        let userSubtree: [String] = ["\(h)/Library/Keychains", "\(h)/Library/Messages", "\(h)/Library/Mail",
                                     "\(h)/Library/Safari", "\(h)/Library/Application Support/AddressBook",
                                     "\(h)/Library/Application Support/Calendars", "\(h)/Library/Calendars",
                                     "\(h)/Library/Accounts", "\(h)/Library/Autosave Information",
                                     "\(h)/Library/Application Support/FileProvider",
                                     "\(h)/Library/Application Support/CloudDocs", "\(h)/Library/Biome",
                                     "\(h)/Library/IdentityServices", "\(h)/Library/HomeKit", "\(h)/Library/Passes",
                                     // Gatekeeper's download history and the LaunchServices database are not logs or junk.
                                     "\(h)/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2",
                                     "\(h)/Library/Preferences/com.apple.LaunchServices.QuarantineEvents",
                                     "\(h)/Library/Preferences/com.apple.LaunchServices",
                                     "\(h)/Library/Application Support/MobileSync/Backup/.", // placeholder, see below
                                     "\(h)/.ssh", "\(h)/.gnupg"]
        let appleStores: [ProtectedPath] = [
            .init(path: "\(h)/Library/Group Containers", match: .childPrefix("group.com.apple."), reason: .denylisted),
            .init(path: "\(h)/Library/Group Containers", match: .childPrefix("systemgroup.com.apple."), reason: .denylisted),
            .init(path: "\(h)/Library/Preferences", match: .childPrefix("systemgroup.com.apple."), reason: .denylisted),
            .init(path: "\(h)/Library/Containers", match: .childPrefix("com.apple."), reason: .denylisted,
                  allowBeneath: ["Data/Library/Caches", "Data/Library/Mail Downloads"]),
            .init(path: "\(h)/Library/Application Support", match: .childPrefix("com.apple."), reason: .denylisted),
            .init(path: "\(h)/Library/Cookies", match: .subtree, reason: .denylisted, diskMapOnly: true),
        ]
        let cloud: [String] = ["\(h)/Library/Mobile Documents", "\(h)/Library/CloudStorage"]
        let own: [String] = ["\(h)/Library/Application Support/\(AppPaths.bundleID)"]
        let suffixes: [String] = [".photoslibrary", ".musiclibrary", ".photolibrary", ".aplibrary", ".fcpbundle",
                                  ".imovielibrary", ".tvlibrary", ".logicx", ".band", ".lrlibrary"]
        return sys.map { ProtectedPath(path: $0, match: .subtree, reason: .systemVolume) }
            + userExact.map { ProtectedPath(path: $0, match: .exact, reason: .userContainerRoot) }
            + userSubtree.filter { !$0.hasSuffix("/.") }.map { ProtectedPath(path: $0, match: .subtree, reason: .denylisted) }
            + appleStores
            + cloud.map { ProtectedPath(path: $0, match: .subtree, reason: .cloudSynced) }
            + own.map { ProtectedPath(path: $0, match: .subtree, reason: .ownData) }
            + suffixes.map { ProtectedPath(path: $0, match: .componentSuffix, reason: .denylisted) }
    }

    /// Added at launch: the running Glint.app (Bundle.main.bundleURL; under DerivedData when run from Xcode) and
    /// the backing file of every attached disk image (`hdiutil info -plist`, key image-path).
    public static func runtime(bundleURL: URL, attachedImagePaths: [String]) -> [ProtectedPath] {
        [ProtectedPath(path: bundleURL.path(percentEncoded: false), match: .subtree, reason: .ownData)]
            + attachedImagePaths.map { ProtectedPath(path: $0, match: .subtree, reason: .denylisted) }
    }

    /// Applied relative to each non-boot volume root: the boot-volume spellings above do not cover a clone,
    /// another macOS install's Data volume, a backup disk or a drive holding other users' home folders.
    public static func relativeToVolume(_ mount: String) -> [ProtectedPath] {
        let subtree = ["System", "Library", "private", "usr", "bin", "sbin", "Users", "Backups.backupdb",
                       ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100", ".MobileBackups"]
        let exact = ["", "Applications", ".Trashes"]
        return subtree.map { ProtectedPath(path: mount + "/" + $0, match: .subtree, reason: .denylisted) }
            + exact.map { ProtectedPath(path: $0.isEmpty ? mount : mount + "/" + $0, match: .exact,
                                        reason: .userContainerRoot) }
    }
}
