// GlintCore platform · ToolRunner+ClassicLoginItems: the `.brokenLoginItems` listing and the
// `.unregisterClassicLoginItem` command behind 정리's broken classic login items.
//
// The listing reads the classic session list through the injected ClassicLoginItemAccess and keeps the entries
// ClassicLoginItemTarget judges broken. The command lists again right before acting: only an entry with the same id
// and URL that is still broken is unregistered (ClassicLoginItemAccess.remove matches id and URL once more on its own
// fresh snapshot). Nothing else is reachable through it: no path, no name, no other entry.
import Foundation

extension ToolRunner {
    /// The rows of the listing; a list LaunchServices will not give is a failed listing, not "nothing broken".
    func brokenLoginItemRows() throws(GlintError) -> [SimulatorDevice] {
        guard let classic else { return [] }
        guard let entries = classic.list() else {
            throw GlintError.toolFailed(command: Self.classicListCommand, status: -1, stderr: "unavailable")
        }
        return entries.filter { ClassicLoginItemTarget.isBroken($0, probe: targetProbe) }.map(ClassicLoginItemTarget.row)
    }

    /// The entry the command names, as it stands now: same id, same URL, still broken. nil otherwise.
    func currentBrokenEntry(itemID: UInt32, url: URL?) -> ClassicLoginItem? {
        classic?.list()?.first { entry in
            entry.itemID == itemID && entry.url == url && ClassicLoginItemTarget.isBroken(entry, probe: targetProbe)
        }
    }

    func unregisterClassicLoginItem(itemID: UInt32, url: URL?, command: ToolCommand,
                                    started: ContinuousClock.Instant) -> ToolResult {
        func finish(_ status: Int32, _ detail: String) -> ToolResult {
            ToolResult(command: command, exitStatus: status, stderrTail: ToolOutputParser.composeTail(notes: [detail], stderr: Data()),
                       durationSeconds: started.duration(to: .now).seconds)
        }
        guard let classic else { return finish(Status.notInstalled, "classic login items unavailable") }
        // A list LaunchServices will not give is a failure of its own: it must not read as "the entry was fixed".
        guard let entries = classic.list() else {
            Log.dispose.error("classic login item \(itemID, privacy: .private): the list could not be read, nothing unregistered")
            return finish(Status.launchFailed, "\(Self.classicListCommand) unavailable")
        }
        let stillBroken = entries.first { entry in
            entry.itemID == itemID && entry.url == url && ClassicLoginItemTarget.isBroken(entry, probe: targetProbe)
        }
        guard let entry = stillBroken else { return finish(Status.changedSinceReview, "skipped: no longer listed as broken") }
        switch classic.remove(entry) {
        case .success:
            return finish(0, "")
        case .failure(let error):
            Log.dispose.error("classic login item \(itemID, privacy: .private) not unregistered: \(String(describing: error), privacy: .private)")
            return finish(Self.status(of: error), "\(error)")
        }
    }

    static let classicListCommand = "LSSharedFileListCopySnapshot"

    /// A remove error as an exit status: gone meanwhile is "changed since review", a failed call keeps its status.
    static func status(of error: GlintError) -> Int32 {
        switch error {
        case .notFound: Status.changedSinceReview
        case .toolFailed(_, let status, _): status == 0 ? Status.launchFailed : status
        default: Status.launchFailed
        }
    }
}
