// GlintCore model · Privileged: the app's view of the helper daemon (research/DECISIONS.md D8-1) and of purgeable
// space recovery (D8-3). Requests and rules come from GlintHelperKit; this file adds the registration state and the
// service protocols the stores use.
import Foundation
@_exported import GlintHelperKit

public enum HelperStatus: Sendable, Hashable {
    case notRegistered
    case requiresApproval
    case enabled
    /// The bundle lacks the daemon (an unsigned or hand-built app) or ServiceManagement refused.
    case unavailable(reason: String)

    public var isEnabled: Bool { self == .enabled }
}

public protocol PrivilegedRunning: Sendable {
    func status() async -> HelperStatus
    /// Registers the daemon; the first call ends in `.requiresApproval` until the user allows Glint in Login Items.
    func register() async -> HelperStatus
    func unregister() async -> HelperStatus
    func openApprovalSettings() async
    /// Sends one request to the daemon. Transport failures and a daemon of another protocol version are `.failed`.
    func perform(_ request: HelperRequest) async -> HelperReply.Outcome
}

public struct PurgeableRecoveryProgress: Sendable, Hashable {
    public var recoveredBytes: ByteCount
    public var finished: Bool

    public init(recoveredBytes: ByteCount, finished: Bool) {
        self.recoveredBytes = recoveredBytes
        self.finished = finished
    }
}

public protocol PurgeableRecovering: Sendable {
    /// nil when the private CoreServices entry points are missing on this macOS.
    var isAvailable: Bool { get }
    func estimate(volumePath: String) async -> ByteCount?
    /// Asks macOS to free up to `requestedBytes` on the volume; the stream ends with `finished == true` (or when
    /// cancelled). The real gain is the volume's available capacity before versus after.
    func recover(volumePath: String, requestedBytes: ByteCount) -> AsyncStream<PurgeableRecoveryProgress>
}

public enum MaintenanceAction: Codable, Sendable, Hashable {
    case tool(ToolCommand)
    case privileged(HelperRequest)
    case recoverPurgeableSpace(volumePath: String, requestedBytes: ByteCount)
}
