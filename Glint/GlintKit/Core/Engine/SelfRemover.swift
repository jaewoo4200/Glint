// GlintCore engine · SelfRemover: the live SelfRemoving (설정 › 일반 › Glint 제거).
//
// Only the allow-listed locations of `SelfRemovalPaths` are ever touched; a plan item whose path is not exactly one
// of them is refused. Every location is opened component by component (a symlink anywhere on the way is refused),
// lstat'ed without following, fingerprinted at plan time and re-checked right before the move, then moved through
// its open parent. This is the one remover allowed to move `AppPaths.supportDirectory`: the general disposal path
// still hard-denies it.
//
// The collaborators that act outside the file system are injected: the Trash move (the system Trash in the app, a
// fixture folder in tests), clearing the preferences domain and quitting. In a test process the environment's
// fixture guard refuses every path outside the fixture, and `systemTrash` refuses outright.
import Darwin
import Foundation

public struct SelfRemover: SelfRemoving {
    /// Moves the target to a Trash and answers where it went.
    public typealias TrashMove = @Sendable (borrowing DisposalTarget, _ stagingName: String) -> Result<String, Remover.TrashFailure>

    let environment: EngineEnvironment
    let paths: SelfRemovalPaths
    let privileged: any PrivilegedRunning
    let keys: any AssistantKeyStoring
    let notices: any UserNoticePosting
    let trash: TrashMove
    let clearPreferences: @Sendable () async -> Void
    let quit: @Sendable () async -> Void
    /// Runs right before the settings and history move (the saved window state among them): the app stops writing
    /// that state back (SelfRemovalQuit.prepare).
    let prepareForQuit: @Sendable () async -> Void
    let audit: @Sendable (String) -> Void

    public init(environment: EngineEnvironment, paths: SelfRemovalPaths, privileged: any PrivilegedRunning,
                keys: any AssistantKeyStoring, notices: any UserNoticePosting, trash: @escaping TrashMove,
                clearPreferences: @escaping @Sendable () async -> Void, quit: @escaping @Sendable () async -> Void,
                prepareForQuit: @escaping @Sendable () async -> Void = {},
                audit: @escaping @Sendable (String) -> Void = SelfRemover.logAudit) {
        self.prepareForQuit = prepareForQuit
        self.environment = environment
        self.paths = paths
        self.privileged = privileged
        self.keys = keys
        self.notices = notices
        self.trash = trash
        self.clearPreferences = clearPreferences
        self.quit = quit
        self.audit = audit
    }

    // MARK: Plan

    public func plan(options: SelfRemovalOptions) async -> SelfRemovalPlan {
        let helper = await privileged.status()
        let unregisters = helper == .enabled || helper == .requiresApproval
        var storedKeys: [AssistantProvider] = []
        for provider in AssistantProvider.allCases {
            // A key whose state cannot be read is deleted anyway (deleting a missing item is not an error).
            let present = (try? await keys.contains(provider)) ?? true
            if present { storedKeys.append(provider) }
        }
        var found: [SelfRemovalItem] = []
        var refusals: [SelfRemovalItemKind: SelfRemovalRefusal] = [:]
        for kind in SelfRemovalItemKind.dataKinds {
            switch probe(kind) {
            case .found(let item): found.append(item)
            case .refused(let refusal): refusals[kind] = refusal
            case .absent: break
            }
        }
        let (bundle, skip) = planBundle(refusals: &refusals)
        return SelfRemovalPlan(options: options, unregistersHelper: unregisters, assistantKeys: storedKeys,
                               dataItems: options.removeSettingsAndHistory ? found : [],
                               keptItems: options.removeSettingsAndHistory ? [] : found,
                               appBundle: bundle, bundleSkip: skip,
                               refusals: options.removeSettingsAndHistory ? refusals : refusals.filter { $0.key == .appBundle })
    }

    private func planBundle(refusals: inout [SelfRemovalItemKind: SelfRemovalRefusal]) -> (SelfRemovalItem?, SelfRemovalSkip?) {
        if let skip = paths.bundleSkip { return (nil, skip) }
        switch probe(.appBundle) {
        case .absent: return (nil, .vanished)
        case .refused(let refusal):
            refusals[.appBundle] = refusal
            return (nil, nil)
        case .found(let item):
            return bundleIdentifier(at: item.path) == paths.bundleID ? (item, nil) : (nil, .notGlint)
        }
    }

    private func bundleIdentifier(at bundlePath: String) -> String? {
        let url = URL(filePath: bundlePath).appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            Log.dispose.error("self removal: no readable Info.plist in the bundle")
            return nil
        }
        return plist["CFBundleIdentifier"] as? String
    }

    private enum Probe {
        case found(SelfRemovalItem)
        case refused(SelfRemovalRefusal)
        case absent
    }

    private func probe(_ kind: SelfRemovalItemKind) -> Probe {
        let path = paths.path(for: kind)
        if environment.refusal(forRoot: path) != nil { return .refused(.outsideTestFixture) }
        switch Self.openTarget(path) {
        case .failure(.absent): return .absent
        case .failure(.refused(let refusal)): return .refused(refusal)
        case .failure(.posix(let error)):
            // It may be there: refused, so the sheet lists it and the run does not quit with it left behind.
            Log.dispose.error("self removal: cannot read \(kind.rawValue, privacy: .private): \(error.description, privacy: .private)")
            return .refused(.unreadable)
        case .success(let target):
            switch TreeSizer.size(child: target.leaf, of: target.parent) {
            case .success(let size):
                return .found(SelfRemovalItem(kind: kind, path: path, bytes: size.allocatedBytes, fingerprint: target.fingerprint))
            case .failure(let error):
                Log.dispose.error("self removal: cannot size \(kind.rawValue, privacy: .private): \(String(describing: error), privacy: .private)")
                return .found(SelfRemovalItem(kind: kind, path: path, bytes: target.fingerprint.allocatedBytes,
                                              fingerprint: target.fingerprint, sizeUnknown: true))
            }
        }
    }

    // MARK: Execute

    public func execute(_ plan: SelfRemovalPlan) -> AsyncStream<SelfRemovalEvent> {
        execute(plan, whenEnded: { _ in })
    }

    /// `whenEnded` hears whether the quit was requested once the run is over, even when nobody reads the stream any
    /// more (tests: a dropped stream cancels the run, which must then never quit).
    func execute(_ plan: SelfRemovalPlan, whenEnded: @escaping @Sendable (_ quitRequested: Bool) -> Void) -> AsyncStream<SelfRemovalEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: SelfRemovalEvent.self)
        let task = Task {
            let report = await run(plan) { continuation.yield($0) }
            continuation.yield(.finished(report))
            // The stream ends after the quit request, so a caller that drains it has seen the quit happen.
            if report.quits { await quit() }
            whenEnded(report.quits)
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func run(_ plan: SelfRemovalPlan, emit: (SelfRemovalEvent) -> Void) async -> SelfRemovalReport {
        var results: [SelfRemovalResult] = []
        func record(_ result: SelfRemovalResult) {
            results.append(result)
            emit(.result(result))
        }
        func stopped() -> SelfRemovalReport { SelfRemovalReport(results: results, quits: false) }
        guard !Task.isCancelled else { return stopped() }
        emit(.step(.helper))
        if plan.unregistersHelper {
            record(await unregisterHelper())
            // Keep the app and its recovery UI available if its daemon could not be unregistered.
            if stopped().hasFailures { return stopped() }
        }
        guard !Task.isCancelled else { return stopped() }
        emit(.step(.assistantKeys))
        for provider in plan.assistantKeys {
            guard !Task.isCancelled else { return stopped() }
            record(await removeKey(provider))
        }
        guard !Task.isCancelled else { return stopped() }
        emit(.step(.notices))
        for kind in UserNoticeKind.allCases {
            guard !Task.isCancelled else { return stopped() }
            await notices.withdraw(kind)
        }
        record(SelfRemovalResult(subject: .notices, outcome: .done(trashedPath: nil)))
        emit(.step(.data))
        guard !Task.isCancelled else { return stopped() }
        if plan.options.removeSettingsAndHistory {
            // Window restoration goes off before the saved state moves, or AppKit writes the folder back meanwhile.
            await prepareForQuit()
            // The files move first: clearing the domain makes cfprefsd rewrite or remove the plist behind our back,
            // which would fail the fingerprint check of the preferences file.
            for item in plan.dataItems {
                guard !Task.isCancelled else { return stopped() }
                record(move(item, runID: plan.id))
            }
            for kind in SelfRemovalItemKind.dataKinds { if let r = plan.refusals[kind] { record(refused(kind, r)) } }
            guard !Task.isCancelled else { return stopped() }
            await clearPreferences()
            record(SelfRemovalResult(subject: .preferencesDomain, outcome: .done(trashedPath: nil)))
        }
        emit(.step(.appBundle))
        guard !Task.isCancelled else { return stopped() }
        if let skip = paths.bundleSkip {
            // Re-checked here, not only by the planner: a hand-built plan never moves a development build.
            record(SelfRemovalResult(subject: .item(.appBundle), path: paths.bundlePath, outcome: .skipped(skip)))
        } else if let bundle = plan.appBundle {
            record(move(bundle, runID: plan.id))
        } else if let refusal = plan.refusals[.appBundle] {
            record(refused(.appBundle, refusal))
        } else if let skip = plan.bundleSkip {
            record(SelfRemovalResult(subject: .item(.appBundle), path: paths.bundlePath, outcome: .skipped(skip)))
        }
        var report = SelfRemovalReport(results: results, quits: false)
        report.quits = !report.hasFailures && !Task.isCancelled
        if report.quits { emit(.step(.quit)) }
        return report
    }

    private func refused(_ kind: SelfRemovalItemKind, _ refusal: SelfRemovalRefusal) -> SelfRemovalResult {
        SelfRemovalResult(subject: .item(kind), path: paths.path(for: kind), outcome: .failed(.refused(refusal)))
    }

    private func unregisterHelper() async -> SelfRemovalResult {
        // Only .notRegistered means gone; .unavailable is ServiceManagement refusing to say, so it may still be there.
        let outcome: SelfRemovalResult.Outcome = switch await privileged.unregister() {
        case .notRegistered: .done(trashedPath: nil)
        case .unavailable: .failed(.helperUnconfirmed)
        default: .failed(.helperStillRegistered)
        }
        return SelfRemovalResult(subject: .helper, outcome: outcome)
    }

    private func removeKey(_ provider: AssistantProvider) async -> SelfRemovalResult {
        do {
            try await keys.remove(provider)
            return SelfRemovalResult(subject: .assistantKey(provider), outcome: .done(trashedPath: nil))
        } catch {
            Log.dispose.error("self removal: keychain item \(provider.rawValue, privacy: .private) stayed: \(error)")
            return SelfRemovalResult(subject: .assistantKey(provider), outcome: .failed(.keychain))
        }
    }

    /// Re-derives the item from the allow list, re-opens it and compares identities, then moves it.
    private func move(_ item: SelfRemovalItem, runID: UUID) -> SelfRemovalResult {
        func result(_ outcome: SelfRemovalResult.Outcome) -> SelfRemovalResult {
            SelfRemovalResult(subject: .item(item.kind), path: item.path, outcome: outcome)
        }
        guard paths.kind(of: item.path) == item.kind else { return result(.failed(.refused(.outsideAllowList))) }
        guard environment.refusal(forRoot: item.path) == nil else { return result(.failed(.refused(.outsideTestFixture))) }
        switch Self.openTarget(item.path) {
        case .failure(.absent): return result(.skipped(.vanished))
        case .failure(.refused(let refusal)): return result(.failed(.refused(refusal)))
        case .failure(.posix(let error)): return result(.failed(.trash(error.description)))
        case .success(let target):
            guard Self.sameItem(target.fingerprint, item.fingerprint) else { return result(.failed(.refused(.changed))) }
            if item.kind == .appBundle, bundleIdentifier(at: item.path) != paths.bundleID { return result(.skipped(.notGlint)) }
            let stagingName = ".glint-trash-\(UUID().uuidString)"
            audit(AuditLine(runID: runID, phase: "intent", kind: item.kind, path: item.path, outcome: nil).json)
            let outcome: SelfRemovalResult.Outcome = switch trash(target, stagingName) {
            case .success(let trashed): .done(trashedPath: trashed)
            case .failure(let failure): .failed(.trash(String(describing: failure)))
            }
            audit(AuditLine(runID: runID, phase: "result", kind: item.kind, path: item.path, outcome: "\(outcome)").json)
            return result(outcome)
        }
    }

    /// The same file system object: volume, inode, type and birth time (contents and mtime may change meanwhile).
    static func sameItem(_ a: Fingerprint, _ b: Fingerprint) -> Bool {
        a.fsid == b.fsid && a.inode == b.inode && a.fileType == b.fileType && a.birthtimeNanoseconds == b.birthtimeNanoseconds
    }

    // MARK: Opening

    enum OpenFailure: Error {
        case absent
        case refused(SelfRemovalRefusal)
        case posix(PosixError)
    }

    /// Opens the parent component by component (no symlink anywhere) and lstats the leaf (not a symlink, not dataless).
    static func openTarget(_ path: String) -> Result<DisposalTarget, OpenFailure> {
        let url = URL(filePath: path)
        let leaf = url.lastPathComponent
        let parentPath = url.deletingLastPathComponent().path(percentEncoded: false)
        switch Posix.openComponents(parentPath) {
        case .redirected:
            return .failure(.refused(.symlink))
        case .failed(let error, _):
            if error.isSymlink { return .failure(.refused(.symlink)) }
            return .failure(error.isNotFound ? .absent : .posix(error))
        case .opened(let parent, let canonical):
            let st: stat
            switch parent.lstat(leaf) {
            case .failure(let error): return .failure(error.isNotFound ? .absent : .posix(error))
            case .success(let s): st = s
            }
            guard case .success(let sfs) = parent.statfs() else {
                return .failure(.posix(PosixError(operation: "fstatfs", path: parentPath)))
            }
            let fingerprint = Fingerprint(stat: st, fsid: Posix.fsid(sfs))
            if fingerprint.isSymlink { return .failure(.refused(.symlink)) }
            if fingerprint.isDataless { return .failure(.refused(.dataless)) }
            return .success(DisposalTarget(parent: parent, leaf: leaf, fingerprint: fingerprint, parentPath: canonical))
        }
    }

    // MARK: Live collaborators

    /// The system Trash (`Remover.stageAndTrash`). Refuses in a test process, whatever the fixture.
    public static let systemTrash: TrashMove = { target, stagingName in
        guard !EngineEnvironment.isRunningTests else { return .failure(.trashUnsupported(code: Int(EPERM))) }
        return Remover.stageAndTrash(target, stagingName: stagingName).map(\.trashedPath)
    }

    /// The audit line goes to the unified log: the JSONL deletion log lives in the folder this run moves away.
    public static let logAudit: @Sendable (String) -> Void = { line in
        Log.dispose.notice("self removal \(line, privacy: .private)")
    }

    struct AuditLine: Encodable {
        var ts = Date()
        var runID: UUID
        var phase: String
        var kind: SelfRemovalItemKind
        var path: String
        var outcome: String?

        var json: String {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(self) else { return "{\"phase\":\"\(phase)\",\"kind\":\"\(kind.rawValue)\"}" }
            return String(decoding: data, as: UTF8.self)
        }
    }
}
