// GlintFakes · support: how fast fake streams run, the failure switches, and the one stream builder every fake uses.
//
// Public API:
//   FakeTiming    .instant (tests: no suspension) · .paced(Duration) (a pause per event) · .ui (paced for the app)
//   FakeFailures  option set of failure switches; each one documents exactly which events and errors it produces
import Foundation
import GlintCore

/// How fast fake streams run.
public enum FakeTiming: Sendable, Hashable {
    /// No pause at all: every stream runs to completion as fast as it can (tests).
    case instant
    /// A pause of `step` (times a per-event weight) between events, so screens show their in-between states.
    case paced(Duration)

    /// The pacing the app uses when it runs on fake data.
    public static let ui = FakeTiming.paced(.milliseconds(40))

    var step: Duration? {
        switch self {
        case .instant: nil
        case .paced(let step): step
        }
    }

    /// Sleeps `step × weight`. Throws `CancellationError` at once when the task is cancelled, in both modes.
    func pause(_ weight: Double = 1) async throws {
        guard let step, weight > 0 else {
            try Task.checkCancellation()
            return
        }
        try await Task.sleep(for: step * weight)
    }
}

/// Failure injection. Every switch names the events and errors it produces, so every screen can show its error
/// state and store tests can assert on it. Switches can change while the app runs (`FakeWorld.setFailures`).
public struct FakeFailures: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    /// No Full Disk Access.
    /// - `PermissionChecking.fullDiskAccess()` is `.denied`; `access(to:)` is `.tccDenied` for consent-gated paths
    ///   (the probe candidates, the disk map's consent-gated prefixes and every junk root that requires FDA).
    /// - `JunkScanning`: root specs that require FDA fail `makeRoot` with `.needsFullDiskAccess`, so `userTrash`,
    ///   `volumeTrash`, `mailDownloads` and `iosBackups` finish with `access == .tccDenied` and no items;
    ///   `userCaches` keeps its plain ~/Library/Caches children and loses the container caches.
    /// - `DiskScanning`: consent-gated folders come back as empty nodes with `NodeExtra.needsFullDiskAccess`
    ///   (whatever `ScanRequest.fullDiskAccess` says), their bytes move to the start-up disk's "unscanned" bucket.
    public static let fullDiskAccessDenied = FakeFailures(rawValue: 1 << 0)

    /// `JunkScanning.scan`: every root answers EACCES (`makeRoot` fails with `.posix(EACCES)`). Each category
    /// emits `categoryStarted`, one `progress` with zero items and `categoryFinished` with
    /// `access == .posixDenied` and no items; the stream still ends with `finished`.
    public static let junkRootsUnreadable = FakeFailures(rawValue: 1 << 1)

    /// `DiskScanning.scan`: three `progress` events, then `failed(.rootUnreadable(posixCode: EACCES))`.
    public static let diskScanFails = FakeFailures(rawValue: 1 << 2)

    /// The external "백업 SSD" goes away. `scanTargets()` leaves it out, `usage(for:)` on it throws
    /// `.volumeDisappeared(path:)`, a disk scan on it emits one `progress` then `failed(.volumeDisappeared)`,
    /// `makeRoot` / `admit` / `revalidate` on it refuse with `.vanished`, and every open `changes()` stream gets
    /// `.unmounted(<mount URL>)` when the switch turns on (`.mounted` when it turns off again).
    public static let volumeDisappears = FakeFailures(rawValue: 1 << 3)

    /// `Disposing.execute`: the 2nd planned item fails with `.refused(.busy)` (outcome `.failed`, nothing
    /// disposed); the 3rd is `.partial` with `.partial(remainingEntries: 3, firstFailedPath:, posixCode: EBUSY)`
    /// and half its bytes freed when it was a folder going away permanently, or `.failed` with
    /// `.error(.posix(code: EACCES, operation: "trashItem", path:))` otherwise. Every other item succeeds.
    public static let partialDisposalFailure = FakeFailures(rawValue: 1 << 4)

    /// `IgnoreListStoring` `load` / `add` / `remove` / `removeAll` throw `.ignoreListUnavailable(path:)`, and
    /// `Disposing.execute` fails closed: every item `.failed` with `.error(.ignoreListUnavailable(path:))`.
    /// `IgnoreListStoring.reset()` is the way out: it empties the list and turns this switch off.
    public static let ignoreListUnavailable = FakeFailures(rawValue: 1 << 5)

    /// `DeletionLogging.append` throws `.posix(code: ENOSPC, operation: "write", path: <log>)`, so
    /// `Disposing.execute` fails every item at its intent record (outcome `.failed`, nothing disposed).
    public static let deletionLogFails = FakeFailures(rawValue: 1 << 6)

    /// `ToolRunning.list` / `preview` throw `.toolFailed(command:status: 1, stderr:)`; `run` returns exit
    /// status 1 with that stderr and changes nothing.
    public static let toolFails = FakeFailures(rawValue: 1 << 7)

    /// The documents do not decode: `DocumentStoring.load` keeps the bad copy aside and returns the store's default
    /// (never throws), as the live JSON store does. `save` still works; the next load finds it corrupt again.
    public static let corruptDocuments = FakeFailures(rawValue: 1 << 8)

    /// The documents cannot be read or written (an I/O failure): `DocumentStoring.load` and `save` throw
    /// `.corruptStore(path:)`, the one error the UI shows a banner for.
    public static let documentsUnreadable = FakeFailures(rawValue: 1 << 10)

    /// `WorkspaceActions.openFullDiskAccessSettings()` / `openLoginItemsSettings()` / `openNotificationSettings()`
    /// return false (the screen falls back to written steps); `chooseFolder()` returns nil (the user cancelled).
    public static let workspaceRefuses = FakeFailures(rawValue: 1 << 9)

    /// `AppCataloging.scan` emits `.listed` then `.failed(.permissionDenied(path: "/Applications", posixCode: EIO))`
    /// and no `.updated`; `AppsScanning.overview` ends after its first (incomplete) overview.
    public static let appCatalogFails = FakeFailures(rawValue: 1 << 11)

    /// `AppProcessControlling.quit` answers `.timedOut` for every running app (`forceQuit` still works), so an
    /// uninstall reports the app skipped with `UninstallToken.quitTimedOut` and bootstraps its jobs again.
    public static let appWillNotQuit = FakeFailures(rawValue: 1 << 12)

    /// `UserNoticePosting.requestAuthorization` answers `.denied` (the user said no to the system prompt), so no
    /// notice is ever posted; `authorization()` stays `.denied` afterwards.
    public static let noticesDenied = FakeFailures(rawValue: 1 << 13)

    /// `FakeWorld.approveHelper()` does nothing: the user never flips the switch, the helper stays `.requiresApproval`.
    public static let helperApprovalRefused = FakeFailures(rawValue: 1 << 14)

    /// Every helper request but `.ping` answers `.failed(reason: "fake helper failure", exitStatus: 1)`.
    public static let helperFails = FakeFailures(rawValue: 1 << 15)

    /// `PurgeableRecovering.isAvailable` is false (the private CoreServices symbols are missing): the purgeable task
    /// is report-only and a recovery step fails.
    public static let purgeableRecoveryUnavailable = FakeFailures(rawValue: 1 << 16)

    public static let all: FakeFailures = [.fullDiskAccessDenied, .junkRootsUnreadable, .diskScanFails,
                                          .volumeDisappears, .partialDisposalFailure, .ignoreListUnavailable,
                                          .deletionLogFails, .toolFails, .corruptDocuments, .workspaceRefuses,
                                          .documentsUnreadable, .appCatalogFails, .appWillNotQuit, .noticesDenied,
                                          .helperApprovalRefused, .helperFails, .purgeableRecoveryUnavailable]
}

/// Hands events to one stream. `emit` stops the producer (throws `CancellationError`) as soon as the consumer is
/// gone or the task is cancelled, then pauses according to the timing.
struct FakeEmitter<Event: Sendable>: Sendable {
    let continuation: AsyncStream<Event>.Continuation
    let timing: FakeTiming

    func emit(_ event: Event, pause weight: Double = 1) async throws {
        try Task.checkCancellation()
        if case .terminated = continuation.yield(event) { throw CancellationError() }
        try await timing.pause(weight)
    }
}

enum FakeStream {
    /// One producer task per stream. The stream's `onTermination` cancels it, so a consumer that stops listening
    /// (or whose task is cancelled) stops the producer at its next pause or emit. `world` counts live producers so
    /// tests can see that a cancelled stream really stopped.
    static func make<Event: Sendable>(
        of _: Event.Type = Event.self,
        world: FakeWorld,
        timing: FakeTiming,
        buffering: AsyncStream<Event>.Continuation.BufferingPolicy = .unbounded,
        _ produce: @escaping @Sendable (FakeEmitter<Event>) async throws -> Void
    ) -> AsyncStream<Event> {
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: buffering)
        world.producerStarted()
        let task = Task {
            defer {
                // A waiting consumer may resume immediately when finish() signals end-of-stream.
                world.producerEnded()
                continuation.finish()
            }
            try? await produce(FakeEmitter(continuation: continuation, timing: timing))
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// Path helpers shared by the fakes. Sample paths are absolute and normalized ("/" separated, no trailing "/").
enum FakePath {
    static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    static func normalized(_ path: String) -> String {
        "/" + components(path).joined(separator: "/")
    }

    static func normalized(_ url: URL) -> String { normalized(url.path(percentEncoded: false)) }

    static func parent(_ path: String) -> String? {
        let c = components(path)
        guard !c.isEmpty else { return nil }
        return "/" + c.dropLast().joined(separator: "/")
    }

    static func name(_ path: String) -> String { components(path).last ?? "/" }

    static func join(_ path: String, _ name: String) -> String { path == "/" ? "/" + name : path + "/" + name }

    /// `path` is `ancestor` or lies beneath it (component-wise, case-folded like the default APFS volume).
    static func isWithin(_ path: String, _ ancestor: String) -> Bool {
        let a = components(ancestor.lowercased()), p = components(path.lowercased())
        return p.count >= a.count && Array(p.prefix(a.count)) == a
    }

    static func isStrictlyWithin(_ path: String, _ ancestor: String) -> Bool {
        isWithin(path, ancestor) && components(path).count > components(ancestor).count
    }
}
