// GlintCore platform · HelperClient: the live PrivilegedRunning. SMAppService for the daemon's registration state,
// one NSXPCConnection per request (the daemon is launched on demand and may exit between calls), a bounded wait,
// and the same HelperRules check before anything leaves the app.
import Foundation
import ServiceManagement

public struct HelperClient: PrivilegedRunning {
    public var timeout: Duration

    public init(timeout: Duration = .seconds(120)) {
        self.timeout = timeout
    }

    private var service: SMAppService { SMAppService.daemon(plistName: GlintHelper.plistName) }

    public func status() async -> HelperStatus {
        // The daemon's plist and binary live beside Contents/Resources, not in it, so a Bundle resource lookup never
        // finds them (it searches Contents/Resources/<subdirectory>); the real build read "사용할 수 없음" that way.
        guard Self.bundleHasHelper(Bundle.main.bundleURL) else {
            return .unavailable(reason: "the app bundle has no helper")
        }
        return Self.map(service.status)
    }

    /// Both halves of the helper as SMAppService.daemon needs them: Contents/Library/LaunchDaemons/<label>.plist and
    /// the BundleProgram it names, Contents/MacOS/GlintHelper.
    static func bundleHasHelper(_ bundleURL: URL) -> Bool {
        let plist = bundleURL.appending(path: "Contents/Library/LaunchDaemons/\(GlintHelper.plistName)")
        let program = bundleURL.appending(path: "Contents/MacOS/GlintHelper")
        return FileManager.default.fileExists(atPath: plist.path) && FileManager.default.fileExists(atPath: program.path)
    }

    public func register() async -> HelperStatus {
        guard Self.bundleHasHelper(Bundle.main.bundleURL) else { return .unavailable(reason: "no helper") }
        do {
            try service.register()
        } catch let error as NSError where error.domain == "SMAppServiceErrorDomain" && error.code == 1 {
            return Self.map(service.status)
        } catch {
            return .unavailable(reason: error.localizedDescription)
        }
        return Self.map(service.status)
    }

    public func unregister() async -> HelperStatus {
        guard Self.bundleHasHelper(Bundle.main.bundleURL) else { return .unavailable(reason: "no helper") }
        do {
            try await service.unregister()
        } catch {
            Log.app.error("helper unregister failed: \(String(describing: error), privacy: .private)")
        }
        return Self.map(service.status)
    }

    public func openApprovalSettings() async {
        SMAppService.openSystemSettingsLoginItems()
    }

    public func perform(_ request: HelperRequest) async -> HelperReply.Outcome {
        guard Self.bundleHasHelper(Bundle.main.bundleURL) else { return .refused(reason: "no helper") }
        if let refusal = Self.preflight(request) { return .refused(reason: refusal.reason) }
        guard let data = try? HelperWire.encode(request) else { return .failed(reason: "encode", exitStatus: nil) }
        let connection = NSXPCConnection(machServiceName: GlintHelper.machService, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: GlintHelperXPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let timeout = timeout
        let timer = TimeoutTask()
        defer { timer.cancel() }   // an answered request must not leave a two-minute sleeper behind
        let reply: Data? = await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            let box = ResumeOnce(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in box.resume(nil) } as? GlintHelperXPC
            guard let proxy else { box.resume(nil); return }
            proxy.perform(data) { box.resume($0) }
            timer.start(after: timeout) { box.resume(nil) }
        }
        guard let reply, let decoded = try? HelperWire.decode(HelperReply.self, from: reply) else {
            return .failed(reason: "no reply from the helper", exitStatus: nil)
        }
        guard decoded.protocolVersion == GlintHelper.protocolVersion else {
            return .failed(reason: "helper protocol \(decoded.protocolVersion), app \(GlintHelper.protocolVersion)", exitStatus: nil)
        }
        return decoded.outcome
    }

    static func preflight(_ request: HelperRequest) -> HelperRules.Refusal? {
        switch request {
        case .ping, .flushDNSCache: nil
        case .reindexSpotlight(let v): HelperRules.checkReindex(volumePath: v)
        case .launchd(let a, let l, let p): HelperRules.checkLaunchd(action: a, label: l, plistPath: p)
        case .trash(let items, let uid, let trash):
            HelperRules.checkTrashDestination(trash, ownerUID: uid) ?? items.lazy.compactMap { HelperRules.checkTrash($0) ?? HelperRules.check($0) }.first
        case .remove(let items): items.lazy.compactMap { HelperRules.checkRemove($0) ?? HelperRules.check($0) }.first
        case .list(let d): HelperRules.checkList(directory: d)
        case .restore(let item, let trashed, let uid, let trash):
            HelperRules.checkRestore(item, trashedPath: trashed, ownerUID: uid, trashPath: trash)
        }
    }

    static func map(_ status: SMAppService.Status) -> HelperStatus {
        switch status {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notRegistered
        @unknown default: .unavailable(reason: "unknown status \(status.rawValue)")
        }
    }
}

/// The bounded wait of one request: a sleeping task that gives up for it, cancelled as soon as the request ends.
private final class TimeoutTask: @unchecked Sendable {
    private var task: Task<Void, Never>?
    private let lock = NSLock()

    func start(after timeout: Duration, _ expire: @escaping @Sendable () -> Void) {
        let task = Task.detached {
            guard (try? await Task.sleep(for: timeout)) != nil else { return }
            expire()
        }
        lock.withLock { self.task = task }
    }

    func cancel() { lock.withLock { task }?.cancel() }
}

/// A continuation that both the reply and the error handler may try to resume; only the first wins.
private final class ResumeOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<Data?, Never>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<Data?, Never>) { self.continuation = continuation }

    func resume(_ value: Data?) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}
