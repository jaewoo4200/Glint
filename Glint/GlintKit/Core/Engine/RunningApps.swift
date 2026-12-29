// GlintCore engine · RunningApps: who might be using an item right now. The live implementation (Platform) asks
// NSWorkspace; the engine only needs the answer.
import Foundation

public protocol RunningAppsProviding: Sendable {
    /// The display name of a running app or process that matches the hint, or nil.
    func runningOwner(matching hint: OwnerHint) async -> String?
}

/// Nothing is running (tests, fakes).
public struct NoRunningApps: RunningAppsProviding {
    public init() {}
    public func runningOwner(matching hint: OwnerHint) async -> String? { nil }
}
