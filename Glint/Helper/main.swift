// GlintHelper · the privileged daemon (research/DECISIONS.md D8-1). launchd starts it as root for the Mach service
// com.jaewoolee.Glint.helper once the user has registered it from Glint (SMAppService.daemon). Every connection must
// satisfy GlintHelper.clientRequirement (Glint's bundle identifier signed by the team); every request is a typed
// HelperRequest, and nothing else is executed. Links GlintHelperKit only.
import Foundation
import GlintHelperKit
import os
import Synchronization

let log = Logger(subsystem: GlintHelper.label, category: "helper")
let helperVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"

/// Connections and the last request, so the daemon can exit when idle: launchd then starts the binary the app
/// bundle holds now on the next connection, which is how an app update reaches the daemon.
final class Activity: Sendable {
    private let state = Mutex((connections: 0, last: ContinuousClock.now))
    func connected() { state.withLock { $0.connections += 1; $0.last = .now } }
    func disconnected() { state.withLock { $0.connections = max(0, $0.connections - 1); $0.last = .now } }
    func touched() { state.withLock { $0.last = .now } }
    func idle(for duration: Duration) -> Bool { state.withLock { $0.connections == 0 && .now - $0.last > duration } }
}

let activity = Activity()

final class HelperService: NSObject, GlintHelperXPC, Sendable {
    let operations = HelperOperations()
    /// The user the connecting process runs as. A request names the user whose Trash it means; the daemon does not
    /// take the app's word for it.
    let clientUID: UInt32

    init(clientUID: UInt32) {
        self.clientUID = clientUID
    }

    func perform(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        activity.touched()
        let outcome: HelperReply.Outcome
        if let decoded = try? HelperWire.decode(HelperRequest.self, from: request) {
            outcome = run(decoded)
            log.notice("\(Self.describe(decoded), privacy: .private) -> \(Self.describe(outcome), privacy: .private)")
        } else {
            outcome = .refused(reason: "undecodable request")
            log.error("refused an undecodable request of \(request.count, privacy: .private) bytes")
        }
        let answer = HelperReply(helperVersion: helperVersion, uid: getuid(), outcome: outcome)
        reply((try? HelperWire.encode(answer)) ?? Data())
    }

    func run(_ request: HelperRequest) -> HelperReply.Outcome {
        switch request {
        case .ping: .ok
        case .flushDNSCache: operations.flushDNSCache()
        case .reindexSpotlight(let volumePath): operations.reindexSpotlight(volumePath: volumePath)
        case .launchd(let action, let label, let plistPath): operations.launchd(action: action, label: label, plistPath: plistPath)
        case .trash(let items, let ownerUID, let trashPath):
            ownerUID == clientUID ? operations.trash(items: items, ownerUID: ownerUID, trashPath: trashPath)
                : .refused(reason: HelperReason.notTheUsersTrash)
        case .remove(let items): operations.remove(items: items)
        case .list(let directory): operations.list(directory: directory)
        case .restore(let item, let trashedPath, let ownerUID, let trashPath):
            ownerUID == clientUID ? operations.restore(item: item, trashedPath: trashedPath, ownerUID: ownerUID, trashPath: trashPath)
                : .refused(reason: HelperReason.notTheUsersTrash)
        }
    }

    static func describe(_ request: HelperRequest) -> String {
        switch request {
        case .ping: "ping"
        case .flushDNSCache: "flushDNSCache"
        case .reindexSpotlight(let v): "reindexSpotlight(\(v))"
        case .launchd(let a, let l, _): "launchd(\(a.rawValue), \(l))"
        case .trash(let items, let uid, _): "trash(\(items.count) items, uid \(uid))"
        case .remove(let items): "remove(\(items.count) items)"
        case .list(let d): "list(\(d))"
        case .restore(let item, _, let uid, _): "restore(\(item.kind.rawValue), uid \(uid))"
        }
    }

    static func describe(_ outcome: HelperReply.Outcome) -> String {
        switch outcome {
        case .ok: "ok"
        case .refused(let r): "refused: \(r)"
        case .failed(let r, let s): "failed(\(s.map(String.init) ?? "-")): \(r)"
        case .items(let items): "items: \(items.filter { $0.outcome == .done }.count)/\(items.count) done"
        case .entries(let entries): "entries: \(entries.count)"
        }
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(GlintHelper.clientRequirement)
        connection.exportedInterface = NSXPCInterface(with: GlintHelperXPC.self)
        connection.exportedObject = HelperService(clientUID: connection.effectiveUserIdentifier)
        activity.connected()
        connection.invalidationHandler = { activity.disconnected() }
        connection.resume()
        log.notice("connection from pid \(connection.processIdentifier, privacy: .private); the requirement is checked on every message")
        return true
    }
}

let delegate = ListenerDelegate()
let listener = NSXPCListener(machServiceName: GlintHelper.machService)
listener.delegate = delegate
listener.resume()
log.notice("GlintHelper \(helperVersion, privacy: .private) listening as uid \(getuid(), privacy: .private)")
/// How often the daemon looks whether it is idle, and how long without a connection counts as idle.
let idleCheckSeconds = 30
let idleLimit = Duration.seconds(60)
let idleTimer = DispatchSource.makeTimerSource(queue: .main)
idleTimer.schedule(deadline: .now() + .seconds(idleCheckSeconds), repeating: .seconds(idleCheckSeconds))
idleTimer.setEventHandler {
    if activity.idle(for: idleLimit) {
        log.notice("idle for a minute with no connection: exiting (launchd restarts the current binary on demand)")
        exit(0)
    }
}
idleTimer.resume()
dispatchMain()
