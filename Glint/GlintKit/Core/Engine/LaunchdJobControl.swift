// GlintCore engine · LaunchdJobControl: the one "boot the job out only when launchd runs it from this very plist"
// rule, shared by LoginItemsEngine (disable / remove), the Uninstaller (its LaunchAgents) and the DisposalEngine
// (정리's broken LaunchAgents). Everything goes through the injected ToolRunning:
//   check      `launchctl print <domain>/<label>` (ToolRunning.launchdJobPlistPath), asked right before acting;
//   bootOut    `launchctl bootout` only when the check says this plist;
//   bootstrap  `launchctl bootstrap <domain> <plist>`: puts a booted-out job back when the next step failed.
import Foundation

public enum LaunchdJobControl {
    /// What launchd says about a label, compared with the plist the caller holds.
    public enum Check: Sendable, Hashable {
        case loadedFromPlist
        case loadedFromAnother(String)
        case notLoaded
    }

    /// The outcome of `bootOutIfLoaded`: the check, and the bootout's result when one was sent.
    public struct Bootout: Sendable, Hashable {
        public var check: Check
        public var result: ToolResult?

        public init(check: Check, result: ToolResult?) {
            self.check = check
            self.result = result
        }

        /// The job was stopped by this call.
        public var bootedOut: Bool { result?.exitStatus == 0 }
        /// A bootout was sent and failed: whatever comes next must not run.
        public var failed: Bool { result.map { $0.exitStatus != 0 } ?? false }
        /// The failure in the run's vocabulary (nil unless `failed`).
        public var failure: DisposalFailure? {
            guard let result, result.exitStatus != 0 else { return nil }
            return .error(.toolFailed(command: LaunchdJobControl.bootoutCommand, status: result.exitStatus, stderr: result.stderrTail))
        }
    }

    public static let bootoutCommand = "launchctl bootout"
    public static let bootstrapCommand = "launchctl bootstrap"

    /// Compares launchd's answer for `label` with `plistPath` (both normalized).
    public static func check(label: String, plistPath: String, domain: LaunchdDomain, tools: any ToolRunning) async -> Check {
        guard let loadedFrom = await tools.launchdJobPlistPath(domain: domain, label: label) else { return .notLoaded }
        return EngineEnvironment.normalized(loadedFrom) == EngineEnvironment.normalized(plistPath)
            ? .loadedFromPlist : .loadedFromAnother(loadedFrom)
    }

    /// `launchctl bootout <domain>/<label>`, no check (the caller checked right before).
    public static func bootOut(label: String, domain: LaunchdDomain, tools: any ToolRunning) async -> ToolResult {
        await tools.run(.launchctlBootout(domain: domain, label: label))
    }

    /// Checks, then boots out only a job loaded from this very plist. Nothing is sent otherwise.
    public static func bootOutIfLoaded(label: String, plistPath: String, domain: LaunchdDomain,
                                       tools: any ToolRunning) async -> Bootout {
        let check = await check(label: label, plistPath: plistPath, domain: domain, tools: tools)
        guard check == .loadedFromPlist else { return Bootout(check: check, result: nil) }
        return Bootout(check: check, result: await bootOut(label: label, domain: domain, tools: tools))
    }

    /// Puts a booted-out job back from its plist (a later step failed).
    public static func bootstrap(plistPath: String, domain: LaunchdDomain, tools: any ToolRunning) async -> ToolResult {
        await tools.run(.launchctlBootstrap(domain: domain, plistPath: plistPath))
    }
}
