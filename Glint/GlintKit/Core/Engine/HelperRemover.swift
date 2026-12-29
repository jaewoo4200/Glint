// GlintCore engine · HelperRemover: the uninstaller's privileged route through Glint's own helper (DECISIONS D8-1),
// and PrivilegedRouter, which picks that route or Finder's at the moment of the call.
//
// HelperRemover sends ONE `HelperRequest.trash` for the batch: every root-owned item as a typed HelperPath (its kind
// and the inode the scan saw), the user's uid and ~/.Trash. HelperRules checks it in the app (HelperClient) and again
// in the daemon, which refuses a path whose inode changed, a symlink, a SIP-protected or protected-label item. The
// daemon answers per item; anything else (refused as a whole, no reply) fails every item, so the uninstaller skips
// those apps and puts their jobs back.
import Darwin
import Foundation

public struct HelperRemover: PrivilegedRemoving {
    public var route: PrivilegedRoute { .helper }
    private let privileged: any PrivilegedRunning
    private let home: String
    private let uid: UInt32

    /// - Parameters:
    ///   - home: the user's home folder (the items land in `<home>/.Trash`, chowned to `uid`).
    public init(privileged: any PrivilegedRunning, home: String, uid: UInt32 = getuid()) {
        self.privileged = privileged
        self.home = home
        self.uid = uid
    }

    public var trashPath: String { home + "/.Trash" }

    public func request(for items: [PrivilegedItem]) -> HelperRequest {
        .trash(items: items.map { HelperPath(path: $0.candidate.path, kind: Self.kind($0.kind), inode: $0.candidate.fingerprint.inode) },
               ownerUID: uid, trashPath: trashPath)
    }

    public func trash(_ items: [PrivilegedItem]) async -> [DisposalItemResult] {
        guard !items.isEmpty else { return [] }
        let outcome = await privileged.perform(request(for: items))
        switch outcome {
        case .items(let replies):
            return items.map { item in
                guard let reply = replies.first(where: { $0.path == item.candidate.path }) else {
                    return Self.result(item, .failed, failure: .error(.toolFailed(command: "helper trash", status: -1, stderr: "no result for the item")))
                }
                return Self.result(item, reply)
            }
        case .refused(let reason):
            return items.map { Self.result($0, .failed, failure: .refused(Self.refusal(reason, path: $0.candidate.path))) }
        case .failed(let reason, let status):
            return items.map { Self.result($0, .failed, failure: .error(.toolFailed(command: "helper trash", status: status ?? -1, stderr: reason))) }
        case .ok, .entries:
            return items.map { Self.result($0, .failed, failure: .error(.toolFailed(command: "helper trash", status: -1, stderr: "unexpected reply"))) }
        }
    }

    static func kind(_ kind: PrivilegedTargetKind) -> HelperPathKind {
        switch kind {
        case .appBundle: .appBundle
        case .launchdPlist: .launchdPlist
        case .privilegedHelper: .privilegedHelper
        }
    }

    static func result(_ item: PrivilegedItem, _ reply: HelperItemResult) -> DisposalItemResult {
        switch reply.outcome {
        case .done: result(item, .trashed, trashedPath: reply.trashedPath)
        case .vanished: result(item, .skipped, failure: .refused(.vanished))
        // A refusal can carry a Trash path: the item (or what was swapped in for it) is there now, so History must know.
        case .refused: result(item, .failed, trashedPath: reply.trashedPath, failure: .refused(refusal(reply.reason ?? "", path: item.candidate.path)))
        case .failed:
            result(item, .failed, failure: .error(.toolFailed(command: "helper trash", status: -1, stderr: reply.reason ?? "failed")))
        }
    }

    static func result(_ item: PrivilegedItem, _ outcome: DisposalOutcome, trashedPath: String? = nil,
                       failure: DisposalFailure? = nil) -> DisposalItemResult {
        DisposalItemResult(id: item.candidate.id, origin: item.candidate.origin, path: item.candidate.path, method: .moveToTrash,
                           outcome: outcome, freedBytes: 0, trashedPath: trashedPath, failure: failure)
    }

    /// A HelperRules refusal reason in the app's own refusal vocabulary (the screens already have words for these).
    public static func refusal(_ reason: String, path: String) -> Refusal {
        switch reason {
        case HelperReason.vanished: .vanished
        case HelperReason.changedSinceScan, HelperReason.changedDuringTheMove: .changed("inode")
        case HelperReason.symbolicLink: .symlinkInPath
        case HelperReason.sipProtected: .sipRestricted
        case HelperReason.protectedLabel: .denylisted(path)
        default: .privilegedTargetNotAllowed
        }
    }
}

/// The uninstaller's one privileged route: the helper when it is enabled at the moment of the call, Finder's Trash
/// (with its own authorisation dialog) otherwise. `route` (what the confirmation sheet names) asks the synchronous
/// probe; `trash` asks the helper itself, so a helper switched off after the plan falls back to Finder.
public struct PrivilegedRouter: PrivilegedRemoving {
    private let privileged: any PrivilegedRunning
    private let helper: any PrivilegedRemoving
    private let fallback: any PrivilegedRemoving
    private let isHelperEnabled: @Sendable () -> Bool

    public init(privileged: any PrivilegedRunning, helper: any PrivilegedRemoving, fallback: any PrivilegedRemoving,
                isHelperEnabled: @escaping @Sendable () -> Bool) {
        self.privileged = privileged
        self.helper = helper
        self.fallback = fallback
        self.isHelperEnabled = isHelperEnabled
    }

    public var route: PrivilegedRoute { isHelperEnabled() ? helper.route : fallback.route }

    public func trash(_ items: [PrivilegedItem]) async -> [DisposalItemResult] {
        if await privileged.status().isEnabled { return await helper.trash(items) }
        return await fallback.trash(items)
    }
}
