// GlintCore platform · FinderTrashService: the v1 privileged route. Finder moves root-owned items to the Trash and
// shows its own authorisation dialog; Glint sends one fixed AppleScript handler per item with the path as an event
// parameter (never a path inside a script string). Needs NSAppleEventsUsageDescription and the
// com.apple.security.automation.apple-events entitlement; the first use asks the user to allow Finder automation.
// Known limit: NSAppleScript runs on the main thread, so Glint's own window stays still while Finder's
// authorisation dialog is up (the dialog itself is Finder's and works). A raw 'core'/'delo' event sent from a
// background thread timed out in a probe on 2026-10-27; revisit when the Finder reply can be captured.
import AppKit
import Darwin
import Foundation

public struct FinderTrashService: PrivilegedRemoving {
    public var route: PrivilegedRoute { .finderAppleEvent }
    private let home: String

    public init(home: String = EngineEnvironment.normalized(URL.homeDirectory.path(percentEncoded: false))) {
        self.home = home
    }

    static let source = """
    on trashitem(itemPath)
        tell application "Finder"
            delete (POSIX file (contents of itemPath) as alias)
        end tell
    end trashitem
    """

    public func trash(_ items: [PrivilegedItem]) async -> [DisposalItemResult] {
        var results: [DisposalItemResult] = []
        for item in items {
            results.append(await trash(item))
        }
        return results
    }

    func trash(_ item: PrivilegedItem) async -> DisposalItemResult {
        let candidate = item.candidate
        let path = candidate.path
        func result(_ outcome: DisposalOutcome, trashedPath: String? = nil, failure: DisposalFailure? = nil) -> DisposalItemResult {
            DisposalItemResult(id: candidate.id, origin: candidate.origin, path: path, method: .moveToTrash, outcome: outcome,
                               freedBytes: 0, trashedPath: trashedPath, failure: failure)
        }
        guard Self.isAllowed(path: path, kind: item.kind) else {
            return result(.failed, failure: .refused(.privilegedTargetNotAllowed))
        }
        var st = stat()
        guard lstat(path, &st) == 0 else { return result(.skipped, failure: .refused(.vanished)) }
        let current = Fingerprint(stat: st, fsid: candidate.fingerprint.fsid)
        if let field = current.changedField(since: candidate.fingerprint) { return result(.failed, failure: .refused(.changed(field))) }

        let error = await MainActor.run { Self.send(path: path) }
        if let error { return result(.failed, failure: .error(error)) }
        guard lstat(path, &st) != 0 else { return result(.failed, failure: .error(.needsAdministrator(path: path))) }
        let name = (path as NSString).lastPathComponent
        let trashed = home + "/.Trash/" + name
        return result(.trashed, trashedPath: lstat(trashed, &st) == 0 ? trashed : nil)
    }

    /// The allow-list, re-checked here so a plan built elsewhere cannot widen it.
    static func isAllowed(path: String, kind: PrivilegedTargetKind) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        switch kind {
        case .appBundle:
            guard path.hasSuffix(".app"), path.hasPrefix("/Applications/") else { return false }
            return EngineEnvironment.components(path).count <= 3
        case .launchdPlist:
            return path.hasSuffix(".plist") && (parent == "/Library/LaunchDaemons" || parent == "/Library/LaunchAgents")
        case .privilegedHelper:
            return parent == "/Library/PrivilegedHelperTools"
        }
    }

    // Four-char codes from ASRegistry.h (Carbon is not imported): 'ascr', 'psbr', 'snam'.
    static let appleScriptSuite: AEEventClass = 0x6173_6372
    static let subroutineEvent: AEEventID = 0x7073_6272
    static let subroutineName: AEKeyword = 0x736E_616D

    /// Runs the handler for one path on the main thread (NSAppleScript is not thread-safe). nil: no error.
    @MainActor
    static func send(path: String) -> GlintError? {
        guard let script = NSAppleScript(source: source) else { return .toolFailed(command: "finder-trash", status: -1, stderr: "script") }
        let event = NSAppleEventDescriptor(eventClass: appleScriptSuite, eventID: subroutineEvent,
                                           targetDescriptor: NSAppleEventDescriptor.null(), returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: "trashitem"), forKeyword: subroutineName)
        let list = NSAppleEventDescriptor.list()
        list.insert(NSAppleEventDescriptor(string: path), at: 1)
        event.setParam(list, forKeyword: AEKeyword(keyDirectObject))
        var error: NSDictionary?
        script.executeAppleEvent(event, error: &error)
        guard let error else { return nil }
        let code = (error[NSAppleScript.errorNumber] as? NSNumber)?.int32Value ?? -1
        let message = (error[NSAppleScript.errorMessage] as? String) ?? "AppleScript error"
        if code == -1743 { return .permissionDenied(path: path, posixCode: EPERM) }   // automation not permitted
        if code == -128 { return .cancelled }                                           // the user cancelled the dialog
        return .toolFailed(command: "finder-trash", status: code, stderr: message)
    }
}
