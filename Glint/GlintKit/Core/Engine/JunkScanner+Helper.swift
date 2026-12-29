// GlintCore engine · JunkScanner+Helper: the system caches and logs children the user cannot read, sized by the
// administrator helper (DECISIONS D8-1, sweep item 14). Only categories with a helper kind, only when the helper is
// enabled, and only for a root where the user's own walk hit a permission denial: then the helper's typed
// `.list(directory:)` is sent once for that root (per scan) and each denied child takes the allocated bytes the
// daemon reported, provided the daemon saw the same inode the admission recorded (the inode the later helper
// `.remove` re-checks), the item is not SIP-restricted, and the daemon evidently sized more than the user could.
// Readable children keep the user's numbers; a name only the helper lists never becomes a row (rows come from the
// user's listing and the safety policy's admission only). A helper that is off, does not answer within the scan's
// deadline, or answers with anything but entries leaves the user's result and its issue in place, and says so in
// the log. A cancelled scan asks nothing more and stops waiting at once.
import Foundation

/// One scan's view of the helper: its status asked at most once, each directory listed at most once, and the whole
/// helper given up after one transport failure or silence (a refusal only gives up that directory).
actor HelperListingSession {
    /// How long one listing may take before the scan goes on without it (HelperClient itself waits two minutes).
    static let defaultDeadline: Duration = .seconds(30)

    private let privileged: (any PrivilegedRunning)?
    private let deadline: Duration
    private var isEnabled: Bool?
    private var isGivenUp = false
    private var listings: [String: [String: HelperEntry]] = [:]
    private var refusedDirectories: Set<String> = []

    init(privileged: (any PrivilegedRunning)?, deadline: Duration = HelperListingSession.defaultDeadline) {
        self.privileged = privileged
        self.deadline = deadline
    }

    /// The helper's entries of `directory` by name; nil when the helper is absent, off, failed, or the scan is
    /// cancelled.
    func entries(of directory: String) async -> [String: HelperEntry]? {
        if let listed = listings[directory] { return listed }
        guard !isGivenUp, !refusedDirectories.contains(directory), !Task.isCancelled, let privileged else { return nil }
        guard await enabled(privileged), !Task.isCancelled else { return nil }
        guard let outcome = await HelperAnswer.first(of: .list(directory: directory), from: privileged, within: deadline) else {
            let why = Task.isCancelled ? "the scan was cancelled" : "no answer within \(deadline)"
            Log.scan.error("helper listing of \(directory, privacy: .private) abandoned: \(why, privacy: .private); not asking again this scan")
            isGivenUp = true
            return nil
        }
        switch outcome {
        case .entries(let entries):
            let byName = Dictionary(entries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            listings[directory] = byName
            return byName
        case .refused:
            Log.scan.error("helper refused listing \(directory, privacy: .private): \(String(describing: outcome), privacy: .private)")
            refusedDirectories.insert(directory)
        default:
            Log.scan.error("helper listing of \(directory, privacy: .private) failed: \(String(describing: outcome), privacy: .private); not asking again this scan")
            isGivenUp = true
        }
        return nil
    }

    private func enabled(_ privileged: any PrivilegedRunning) async -> Bool {
        if let isEnabled { return isEnabled }
        let status = await privileged.status()
        if !status.isEnabled {
            Log.scan.notice("helper not enabled (\(String(describing: status), privacy: .private)); unreadable system items keep the user's size")
        }
        isEnabled = status.isEnabled
        return status.isEnabled
    }
}

/// The first of: the helper's answer, the deadline, the waiting task's cancellation (nil for the last two). The
/// request itself is not cancellable (HelperClient ends it with its own timeout); the scan just stops waiting.
private final class HelperAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var settled = false
    private var outcome: HelperReply.Outcome?
    private var waiter: CheckedContinuation<HelperReply.Outcome?, Never>?

    static func first(of request: HelperRequest, from privileged: any PrivilegedRunning,
                      within deadline: Duration) async -> HelperReply.Outcome? {
        let answer = HelperAnswer()
        Task.detached { answer.settle(await privileged.perform(request)) }
        let timer = Task.detached {
            guard (try? await Task.sleep(for: deadline)) != nil else { return }
            answer.settle(nil)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await answer.value()
        } onCancel: {
            answer.settle(nil)
        }
    }

    private func settle(_ value: HelperReply.Outcome?) {
        let resumed: CheckedContinuation<HelperReply.Outcome?, Never>? = lock.withLock {
            guard !settled else { return nil }
            settled = true
            outcome = value
            defer { waiter = nil }
            return waiter
        }
        resumed?.resume(returning: value)
    }

    private func value() async -> HelperReply.Outcome? {
        await withCheckedContinuation { (continuation: CheckedContinuation<HelperReply.Outcome?, Never>) in
            let ready: HelperReply.Outcome?? = lock.withLock {
                if settled { return .some(outcome) }
                waiter = continuation
                return .none
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}

extension JunkScanner {
    /// The user's sizes of one root's admitted children, with every permission-denied child of a helper-backed
    /// category re-sized from the helper's listing of that root. Same order and count as `sizes`.
    func helperSized(_ def: JunkCategoryDefinition, root: AllowedRoot, candidates: [Candidate], sizes: [TreeSize],
                     session: HelperListingSession) async -> [TreeSize] {
        guard def.helperKind != nil, !Task.isCancelled, sizes.contains(where: Self.needsHelperSize) else { return sizes }
        let directory = policy.environment.systemPath(root.canonicalPath)
        guard let entries = await session.entries(of: directory) else { return sizes }
        return zip(candidates, sizes).map { candidate, size in
            guard Self.needsHelperSize(size) else { return size }
            return Self.helperSize(size, candidate: candidate, entry: entries[candidate.name])
        }
    }

    /// A child the user's walk could not fully read because of BSD permissions (not SIP, not Full Disk Access).
    static func needsHelperSize(_ size: TreeSize) -> Bool { size.issues.permissionDenied > 0 }

    /// The child's size from the helper's entry when the entry is the admitted item (same inode, same kind), is not
    /// SIP-restricted, and counts more than the user could; the user's size otherwise. The helper sizes the whole
    /// subtree, so its bytes replace the user's partial count rather than adding to it; the permission denials it
    /// answered for leave the child's issues together with their sample paths.
    static func helperSize(_ size: TreeSize, candidate: Candidate, entry: HelperEntry?) -> TreeSize {
        guard let entry else {
            Log.scan.notice("helper listing has no entry for \(candidate.path, privacy: .private); keeping the user's size")
            return size
        }
        guard entry.inode == candidate.fingerprint.inode, entry.isDirectory == candidate.fingerprint.isDirectory else {
            Log.scan.notice("helper entry for \(candidate.path, privacy: .private) is another item than the scan admitted; keeping the user's size")
            return size
        }
        guard !entry.isRestricted else {
            Log.scan.notice("\(candidate.path, privacy: .private) is SIP-restricted; the helper cannot remove it, so it keeps the user's size")
            var protected = size
            protected.issues.systemProtected += size.issues.permissionDenied
            protected.issues.permissionDenied = 0
            return protected
        }
        guard entry.allocatedBytes > size.allocatedBytes else {
            Log.scan.notice("the helper could not size \(candidate.path, privacy: .private) beyond the user's count; keeping the issue")
            return size
        }
        var sized = size
        sized.allocatedBytes = entry.allocatedBytes
        let entryMtime = Int64(entry.modifiedAt.timeIntervalSince1970 * Double(nanosecondsPerSecond))
        sized.newestMtimeNanoseconds = max(size.newestMtimeNanoseconds, entryMtime)
        sized.issues = withoutPermissionDenials(size.issues, deniedSamplePaths: size.deniedSamplePaths)
        sized.deniedSamplePaths = []
        return sized
    }

    private static let nanosecondsPerSecond: Int64 = 1_000_000_000

    /// The issues minus the permission denials and their sample paths; the other issues and their paths stay.
    static func withoutPermissionDenials(_ issues: ScanIssues, deniedSamplePaths: [String]) -> ScanIssues {
        var kept = issues
        kept.permissionDenied = 0
        var denied = deniedSamplePaths
        kept.samplePaths = issues.samplePaths.filter { path in
            guard let index = denied.firstIndex(of: path) else { return true }
            denied.remove(at: index)
            return false
        }
        if kept.total == 0 { kept.samplePaths = [] }
        return kept
    }
}
