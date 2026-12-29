// GlintCore model · Tools: simctl / launchctl / pkgutil / tmutil commands and the read-only listings behind tool rows.
import Foundation

public enum LaunchdDomain: Codable, Sendable, Hashable {
    case gui(uid: UInt32)   // launchctl bootout gui/<uid>/<label>
    case system             // admin
}

/// Every destructive command names the reviewed items. `simctl delete unavailable`, `--set previews delete all`
/// and `runtime delete --unusable` act on whatever matches at run time, so they are never used.
public enum ToolCommand: Codable, Sendable, Hashable {
    case simctlDelete(udids: [String])                       // simctl delete <udid>...
    case simctlPreviewsDelete(udids: [String])               // simctl --set previews delete <udid>...
    case simctlRuntimeDelete(identifier: String, dryRun: Bool)
    case launchctlBootout(domain: LaunchdDomain, label: String)
    case launchctlBootstrap(domain: LaunchdDomain, plistPath: String)   // rollback of a skipped uninstall
    case pkgutilForget(packageID: String)                    // admin
    case tmutilDeleteLocalSnapshot(date: String)             // tmutil deletelocalsnapshots <date>
    case dockerSystemPrune                                   // docker system prune -f (opt-in)
    case brewCleanup                                         // brew cleanup --prune=all
    case flushDNSCache                                       // dscacheutil -flushcache (+ killall -HUP mDNSResponder needs admin)
    case reindexSpotlight(volumePath: String)                // mdutil -E (admin)
    /// Unregisters one classic "open at login" entry (LSSharedFileList), named by its id and URL only. Executed by
    /// ClassicLoginItemAccess.remove, which re-matches both in a fresh snapshot; no file is touched.
    case unregisterClassicLoginItem(itemID: UInt32, url: URL?)
}

/// Read-only listings that turn tool state into reviewable rows (one row per device / runtime).
public enum ToolListing: String, Codable, Sendable, Hashable {
    case unavailableSimulators   // simctl list -j devices -> isAvailable == false
    case previewSimulators       // simctl --set previews list -j devices
    case unusableRuntimes        // simctl runtime list -j (+ delete --dry-run per identifier)
    case localSnapshots          // tmutil listlocalsnapshots /
    case brokenLoginItems        // classic session login items whose target is gone (ClassicLoginItemTarget)
}

public struct SimulatorDevice: Codable, Sendable, Identifiable, Hashable {
    public var id: String          // UDID
    public var name: String
    public var runtime: String
    public var state: String
    public var isAvailable: Bool

    public init(id: String, name: String, runtime: String, state: String, isAvailable: Bool) {
        self.id = id
        self.name = name
        self.runtime = runtime
        self.state = state
        self.isAvailable = isAvailable
    }
}

public struct ToolPreview: Codable, Sendable, Hashable {
    public var command: ToolCommand
    public var affectedItems: [String]
    public var estimatedBytes: ByteCount?

    public init(command: ToolCommand, affectedItems: [String], estimatedBytes: ByteCount? = nil) {
        self.command = command
        self.affectedItems = affectedItems
        self.estimatedBytes = estimatedBytes
    }
}

public struct ToolResult: Codable, Sendable, Hashable {
    public var command: ToolCommand
    public var exitStatus: Int32
    public var stderrTail: String
    public var durationSeconds: Double

    public init(command: ToolCommand, exitStatus: Int32, stderrTail: String, durationSeconds: Double) {
        self.command = command
        self.exitStatus = exitStatus
        self.stderrTail = stderrTail
        self.durationSeconds = durationSeconds
    }
}

/// xcrun simctl / launchctl / pkgutil / tmutil through Process (never a shell string).
public protocol ToolRunning: Sendable {
    func preview(_ command: ToolCommand) async throws(GlintError) -> ToolPreview
    /// execute re-lists right before running and drops any UDID whose state changed since review.
    func run(_ command: ToolCommand) async -> ToolResult
    func list(_ listing: ToolListing) async throws(GlintError) -> [SimulatorDevice]
    /// Before a bootout: `launchctl print <domain>/<label>` must report the same plist path as the item.
    func launchdJobPlistPath(domain: LaunchdDomain, label: String) async -> String?
    /// `launchctl print <domain>` + `launchctl print-disabled <domain>` as one snapshot: every service's pid and the
    /// disabled / enabled sets. Readable without root for the user's gui domain and, read-only, the system domain.
    func launchdDomainState(_ domain: LaunchdDomain) async -> LaunchdDomainState
}
