// GlintCore model · Permissions: Full Disk Access probe and AppKit side effects behind protocols.
import Foundation

public enum FullDiskAccessProbe {
    /// Probe with open(2). EPERM takes precedence over readable locations.
    /// File existence by itself says nothing about read access.
    /// No ~/Library/Containers entry: opening another app's container before FDA is known may raise the
    /// "data from other apps" prompt.
    public static let candidates: [String] = [
        "~/Library/Safari",
        "~/.Trash",
        "~/Library/Mail",
        "/Library/Preferences/com.apple.TimeMachine.plist",
        "~/Library/Application Support/com.apple.TCC/TCC.db",
    ]
}

public enum SystemSettingsLink {
    /// Try in order; fall back to written steps if neither opens.
    public static let fullDiskAccess: [String] = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
    ]
    public static let loginItems: [String] = [
        "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
    ]
    static let notificationsPane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"

    /// System Settings › 알림, on the app's own page when the bundle has an identifier (`?id=<bundle id>`).
    public static func notifications(bundleID: String?) -> [String] {
        [notificationsPane + (bundleID.map { "?id=\($0)" } ?? "")]
    }
}

public protocol PermissionChecking: Sendable {
    /// Multi-probe; re-run at launch and on NSApplication.didBecomeActiveNotification.
    func fullDiskAccess() async -> FullDiskAccessStatus
    /// Per-root probe so each category can report "needs Full Disk Access" on its own.
    func access(to root: URL) async -> RootAccess
}

/// AppKit side effects behind a Foundation-only protocol (live impl in GlintCore/Platform uses NSWorkspace).
public protocol WorkspaceActions: Sendable {
    func openFullDiskAccessSettings() async -> Bool
    func openLoginItemsSettings() async -> Bool
    /// System Settings › 알림 on Glint's own page. False when the link did not open.
    func openNotificationSettings() async -> Bool
    /// New instance of Bundle.main.bundleURL, then terminate (FDA needs a relaunch).
    func relaunch() async
    func revealInFinder(_ urls: [URL]) async
    func chooseFolder() async -> URL?
    func quickLook(_ urls: [URL]) async
}
