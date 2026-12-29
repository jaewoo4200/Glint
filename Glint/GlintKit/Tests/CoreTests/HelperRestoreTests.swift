import Darwin
import Foundation
@testable import GlintCore
import GlintHelperKit
import Synchronization
import Testing

// The helper's descriptor-based file work and its `restore` (protocol 3). What `trash` moved into the user's Trash
// goes back only after the daemon has staged it where nobody else can reach it and checked it there: the scanned
// inode, the right type, for a launchd plist or a helper tool still the system owner's alone, and for a LaunchDaemons
// plist a program that is the system owner's alone too. `trash` moves an item and changes nothing else about it.

private let trashPath = "/Users/me/.Trash"
private let plistPath = "/Library/LaunchDaemons/com.vendor.d.plist"
private let stateFolder = "Library/Application Support/com.jaewoolee.Glint.helper"

@Suite struct HelperRestoreRulesTests {
    private func path(_ p: String, _ kind: HelperPathKind, inode: UInt64 = 7) -> HelperPath { HelperPath(path: p, kind: kind, inode: inode) }

    private func check(_ item: HelperPath, trashed: String, uid: UInt32 = 501, trash: String = trashPath) -> HelperRules.Refusal? {
        HelperRules.checkRestore(item, trashedPath: trashed, ownerUID: uid, trashPath: trash)
    }

    @Test func acceptsATrashedItemBackFromThatUsersTrash() {
        let plist = path(plistPath, .launchdPlist)

        #expect(check(plist, trashed: "/Users/me/.Trash/com.vendor.d.plist") == nil)
        #expect(check(plist, trashed: "/Users/me/.Trash/com.vendor.d 2.plist") == nil)
        #expect(check(path("/Applications/Vendor.app", .appBundle), trashed: "/Users/me/.Trash/Vendor 1.app") == nil)
        #expect(check(path("/Library/PrivilegedHelperTools/com.vendor.tool", .privilegedHelper), trashed: "/Users/me/.Trash/com.vendor.tool") == nil)
    }

    @Test func refusesATrashedPathThatIsNotADirectVisibleChildOfThatTrash() {
        let plist = path(plistPath, .launchdPlist)

        #expect(check(plist, trashed: "/Users/other/.Trash/com.vendor.d.plist") != nil)
        #expect(check(plist, trashed: "/Users/me/.Trash/sub/com.vendor.d.plist") != nil)
        #expect(check(plist, trashed: "/Users/me/.Trash/.com.vendor.d.plist") != nil)
        #expect(check(plist, trashed: "/Users/me/.Trash/../Documents/com.vendor.d.plist") != nil)
        #expect(check(plist, trashed: "/Users/me/.Trash") != nil)
        #expect(check(plist, trashed: "/Users/me/.Trash/com.vendor.d.txt") != nil)
    }

    @Test func refusesKindsThatAreNeverTrashedProtectedLabelsAndRoot() {
        #expect(check(path("/Library/Caches/com.vendor.cache", .systemCacheEntry), trashed: "/Users/me/.Trash/com.vendor.cache") != nil)
        #expect(check(path("/Library/LaunchDaemons/com.apple.x.plist", .launchdPlist), trashed: "/Users/me/.Trash/com.apple.x.plist") != nil)
        #expect(check(path("/Users/me/Documents/a.plist", .launchdPlist), trashed: "/Users/me/.Trash/a.plist") != nil)
        #expect(check(path(plistPath, .launchdPlist), trashed: "/Users/me/.Trash/com.vendor.d.plist", uid: 0) != nil)
        #expect(check(path(plistPath, .launchdPlist), trashed: "/tmp/com.vendor.d.plist", trash: "/tmp") != nil)
    }
}

/// A fixture standing in for "/", and a daemon over it. `systemOwner` defaults to the test's own user, so the files
/// a test creates count as the system owner's; pass 0 to see what the daemon does with a file root does not own.
private struct HelperHarness {
    let fx: Fixture
    let ops: HelperOperations
    let uid = getuid()

    init(systemOwner: UInt32 = getuid()) throws {
        // The rules only take a login user's Trash (uid >= 500), and the fixture's files belong to whoever runs the
        // tests: under root or a service account these suites cannot run, and they say so instead of passing unseen.
        try #require(getuid() >= 500, "the helper file suites need a login user (uid >= 500)")
        let fixture = try Fixture()
        try fixture.dir("Users/me/.Trash")
        try fixture.dir("Library/LaunchDaemons")
        try fixture.dir("Library/Application Support")
        fx = fixture
        ops = HelperOperations(root: fixture.canonicalRoot, run: { _, _ in (0, "") }, systemOwner: systemOwner)
    }

    func item(_ path: String, _ kind: HelperPathKind) -> HelperPath { HelperPath(path: path, kind: kind, inode: ops.probe(path).inode) }

    /// A launchd job plist at `path` (inside the fixture) that starts `program`; the program file is created too
    /// unless `programMode` is nil.
    @discardableResult
    func job(at path: String = plistPath, program: String = "/Library/Vendor/tool", programMode: mode_t? = 0o755) throws -> Data {
        if let programMode {
            let url = try fx.file(String(program.dropFirst()), bytes: 64, fill: 9)
            chmod(url.path(percentEncoded: false), programMode)
        }
        let label = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let data = try PropertyListSerialization.data(fromPropertyList: ["Label": label, "ProgramArguments": [program, "--serve"]],
                                                      format: .xml, options: 0)
        let url = fx.root.appending(path: String(path.dropFirst()))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        chmod(url.path(percentEncoded: false), 0o644)
        return data
    }

    func trashResult(_ item: HelperPath) throws -> HelperItemResult {
        guard case .items(let results) = ops.trash(items: [item], ownerUID: uid, trashPath: trashPath) else { throw HarnessFailure() }
        return try #require(results.first)
    }

    /// Trashes one item and returns where it landed.
    func trash(_ item: HelperPath) throws -> String { try #require(try trashResult(item).trashedPath) }

    func restore(_ item: HelperPath, from trashed: String) -> HelperItemResult? {
        guard case .items(let results) = ops.restore(item: item, trashedPath: trashed, ownerUID: uid, trashPath: trashPath) else { return nil }
        return results.first
    }

    /// Puts a trashed item where an interrupted restore would have left it.
    func stage(_ trashed: String, inode: UInt64) throws {
        let staging = try fx.dir("\(stateFolder)/staging")
        chmod(fx.root.appending(path: stateFolder).path(percentEncoded: false), 0o700)
        chmod(staging.path(percentEncoded: false), 0o700)
        try FileManager.default.moveItem(at: fx.root.appending(path: relative(trashed)), to: staging.appending(path: "\(inode)"))
    }

    func names(in relative: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: fx.root.appending(path: relative).path(percentEncoded: false))) ?? []).sorted()
    }

    func bytes(_ relative: String) -> Data? { try? Data(contentsOf: fx.root.appending(path: relative)) }
    func inode(_ relative: String) -> UInt64 { ops.probe("/" + relative).inode }
    func owner(_ relative: String) -> UInt32 { ops.probe("/" + relative).ownerUID }
    func relative(_ shown: String) -> String { String(shown.dropFirst()) }
}

private struct HarnessFailure: Error {}

@Suite struct HelperTrashOperationsTests {
    @Test func trashMovesTheItemAndChangesNothingElseAboutIt() throws {
        let h = try HelperHarness()
        try h.job()
        try h.fx.file("Applications/Vendor.app/Contents/MacOS/Vendor", bytes: 5_000, fill: 3)
        let plist = h.item(plistPath, .launchdPlist)
        let app = h.item("/Applications/Vendor.app", .appBundle)

        let plistResult = try h.trashResult(plist)
        let appResult = try h.trashResult(app)

        #expect(plistResult.outcome == .done && plistResult.reason == nil)
        #expect(plistResult.trashedPath == "/Users/me/.Trash/com.vendor.d.plist")
        #expect(appResult.trashedPath == "/Users/me/.Trash/Vendor.app")
        #expect(h.inode("Users/me/.Trash/com.vendor.d.plist") == plist.inode)
        #expect(h.inode("Users/me/.Trash/Vendor.app") == app.inode)
        #expect(h.owner("Users/me/.Trash/Vendor.app") == h.uid && h.owner("Users/me/.Trash/Vendor.app/Contents/MacOS/Vendor") == h.uid)
        #expect(h.bytes("Users/me/.Trash/Vendor.app/Contents/MacOS/Vendor") == Data(repeating: 3, count: 5_000))
    }

    @Test func theTrashMustBeARealFolderOfThatUser() throws {
        let h = try HelperHarness()
        try h.fx.file("Applications/Vendor.app/Contents/Info.plist", bytes: 10)
        try h.fx.dir("Users/other/elsewhere")
        try h.fx.symlink("Users/other/.Trash", to: "elsewhere")
        let item = h.item("/Applications/Vendor.app", .appBundle)

        let throughALink = h.ops.trash(items: [item], ownerUID: h.uid, trashPath: "/Users/other/.Trash")
        let restoreThroughALink = h.ops.restore(item: item, trashedPath: "/Users/other/.Trash/Vendor.app", ownerUID: h.uid, trashPath: "/Users/other/.Trash")
        let noTrashAtAll = h.ops.trash(items: [item], ownerUID: h.uid, trashPath: "/Users/nobody/.Trash")

        #expect(throughALink == .refused(reason: HelperReason.notTheUsersTrash))
        #expect(restoreThroughALink == .refused(reason: HelperReason.notTheUsersTrash))
        #expect(noTrashAtAll == .refused(reason: HelperReason.notTheUsersTrash))
        #expect(h.fx.exists("Applications/Vendor.app"))
        #expect(h.names(in: "Users/other/elsewhere").isEmpty)
    }

    @Test func removeEmptiesNestedFoldersAndNeverFollowsALinkInsideTheEntry() throws {
        let h = try HelperHarness()
        try h.fx.file("Library/Caches/com.vendor.cache/a/b/deep.bin", bytes: 40_000, fill: 1)
        try h.fx.file("Library/Caches/com.vendor.cache/top.bin", bytes: 40_000, fill: 2)
        try h.fx.file("outside/keep.txt", bytes: 10)
        try h.fx.symlink("Library/Caches/com.vendor.cache/a/link", to: "../../../../outside")
        let item = h.item("/Library/Caches/com.vendor.cache", .systemCacheEntry)

        guard case .items(let results) = h.ops.remove(items: [item]) else { Issue.record("expected items"); return }

        #expect(results.first?.outcome == .done)
        #expect((results.first?.freedBytes ?? 0) >= 80_000)
        #expect(!h.fx.exists("Library/Caches/com.vendor.cache"))
        #expect(h.fx.exists("outside/keep.txt"))
    }

    @Test func anEntryThatCouldOnlyBePartlyRemovedSaysWhatWentAndStaysFailed() throws {
        let h = try HelperHarness()
        try h.fx.file("Library/Caches/com.vendor.cache/free.bin", bytes: 40_000, fill: 1)
        try h.fx.file("Library/Caches/com.vendor.cache/locked/stuck.bin", bytes: 40_000, fill: 2)
        let locked = h.fx.root.appending(path: "Library/Caches/com.vendor.cache/locked").path(percentEncoded: false)
        chmod(locked, 0o555)   // nothing inside can be unlinked by the user running the test
        defer { chmod(locked, 0o755) }
        let item = h.item("/Library/Caches/com.vendor.cache", .systemCacheEntry)

        guard case .items(let results) = h.ops.remove(items: [item]) else { Issue.record("expected items"); return }

        #expect(results.first?.outcome == .failed)
        #expect((results.first?.freedBytes ?? 0) >= 40_000)
        #expect(results.first?.reason != nil)
        #expect(!h.fx.exists("Library/Caches/com.vendor.cache/free.bin"))
        #expect(h.fx.exists("Library/Caches/com.vendor.cache/locked/stuck.bin"))
    }
}

@Suite struct HelperRestoreOperationsTests {
    @Test func aTrashedLaunchDaemonGoesBackAsTheSameFile() throws {
        let h = try HelperHarness()
        let written = try h.job()
        let item = h.item(plistPath, .launchdPlist)
        let trashed = try h.trash(item)

        let result = h.restore(item, from: trashed)

        #expect(result?.outcome == .done)
        #expect(h.inode("Library/LaunchDaemons/com.vendor.d.plist") == item.inode)
        #expect(h.bytes("Library/LaunchDaemons/com.vendor.d.plist") == written)
        #expect(h.names(in: "Users/me/.Trash").isEmpty)
        #expect(h.names(in: "Library/LaunchDaemons") == ["com.vendor.d.plist"])
        #expect(h.names(in: "\(stateFolder)/staging").isEmpty)
    }

    @Test func aLaunchDaemonWhoseProgramIsMissingOrNotTheSystemOwnersAloneIsRefused() throws {
        let h = try HelperHarness()
        try h.job(at: "/Library/LaunchDaemons/com.vendor.gone.plist", program: "/Library/Vendor/gone", programMode: nil)
        try h.job(at: "/Library/LaunchDaemons/com.vendor.open.plist", program: "/Library/Vendor/open", programMode: 0o775)
        try h.fx.file("Library/LaunchDaemons/com.vendor.raw.plist", bytes: 40, fill: 7)   // not a property list
        let items = ["gone", "open", "raw"].map { h.item("/Library/LaunchDaemons/com.vendor.\($0).plist", .launchdPlist) }
        let trashed = try items.map { try h.trash($0) }

        let results = zip(items, trashed).map { h.restore($0, from: $1) }

        #expect(results.map { $0?.reason } == [HelperReason.programNotRoots, HelperReason.programNotRoots, HelperReason.unreadableJob])
        #expect(h.names(in: "Library/LaunchDaemons").isEmpty)
        #expect(h.names(in: "Users/me/.Trash").count == 3)
        #expect(h.names(in: "\(stateFolder)/staging").isEmpty)
    }

    @Test func aLaunchDaemonWhoseProgramIsALinkHasASecondNameOrSitsInAFolderOthersCanWriteIsRefused() throws {
        let h = try HelperHarness()
        try h.fx.file("Library/Real/tool", bytes: 64)
        try h.job(at: "/Library/LaunchDaemons/com.vendor.link.plist", program: "/Library/Vendor/link", programMode: nil)
        try h.fx.symlink("Library/Vendor/link", to: "../Real/tool")
        try h.job(at: "/Library/LaunchDaemons/com.vendor.two.plist", program: "/Library/Vendor/two")
        try h.fx.hardlink("Library/Vendor/two-again", to: "Library/Vendor/two")
        try h.job(at: "/Library/LaunchDaemons/com.vendor.loose.plist", program: "/Library/Loose/tool")
        chmod(h.fx.root.appending(path: "Library/Loose").path(percentEncoded: false), 0o775)
        let items = ["link", "two", "loose"].map { h.item("/Library/LaunchDaemons/com.vendor.\($0).plist", .launchdPlist) }
        let trashed = try items.map { try h.trash($0) }

        let results = zip(items, trashed).map { h.restore($0, from: $1) }

        #expect(results.map { $0?.reason } == Array(repeating: HelperReason.programNotRoots, count: 3))
        #expect(h.names(in: "Library/LaunchDaemons").isEmpty)
    }

    @Test func aProgramInsideARootOwnedBundleInApplicationsPasses() throws {
        let h = try HelperHarness()
        try h.job(program: "/Applications/Vendor.app/Contents/MacOS/helper")
        chmod(h.fx.root.appending(path: "Applications").path(percentEncoded: false), 0o775)   // as on a real Mac
        let item = h.item(plistPath, .launchdPlist)
        let trashed = try h.trash(item)

        #expect(h.restore(item, from: trashed)?.outcome == .done)
        #expect(h.inode("Library/LaunchDaemons/com.vendor.d.plist") == item.inode)
    }

    @Test func aLaunchAgentAndAHelperToolNeedNoProgramCheck() throws {
        let h = try HelperHarness()
        try h.job(at: "/Library/LaunchAgents/com.vendor.agent.plist", program: "/Applications/Gone.app/Contents/MacOS/agent", programMode: nil)
        let tool = try h.fx.file("Library/PrivilegedHelperTools/com.vendor.tool", bytes: 300, fill: 5)
        chmod(tool.path(percentEncoded: false), 0o755)
        let agent = h.item("/Library/LaunchAgents/com.vendor.agent.plist", .launchdPlist)
        let helperTool = h.item("/Library/PrivilegedHelperTools/com.vendor.tool", .privilegedHelper)
        let trashedAgent = try h.trash(agent)
        let trashedTool = try h.trash(helperTool)

        #expect(h.restore(agent, from: trashedAgent)?.outcome == .done)
        #expect(h.restore(helperTool, from: trashedTool)?.outcome == .done)
        #expect(h.inode("Library/LaunchAgents/com.vendor.agent.plist") == agent.inode)
        #expect(h.bytes("Library/PrivilegedHelperTools/com.vendor.tool") == Data(repeating: 5, count: 300))
    }

    @Test func aSingleFileTheSystemOwnerDoesNotOwnIsRefusedAndStaysInTheTrash() throws {
        let h = try HelperHarness(systemOwner: 0)
        try h.job()
        let item = h.item(plistPath, .launchdPlist)
        let trashed = try h.trash(item)

        let result = h.restore(item, from: trashed)

        #expect(result?.outcome == .refused)
        #expect(result?.reason == HelperReason.notRoots)
        #expect(h.inode(h.relative(trashed)) == item.inode)
        #expect(h.names(in: "Library/LaunchDaemons").isEmpty)
        #expect(h.names(in: "\(stateFolder)/staging").isEmpty)
    }

    @Test func aSingleFileOthersCanWriteOrWithASecondNameIsRefused() throws {
        let h = try HelperHarness()
        try h.job(at: "/Library/LaunchDaemons/com.vendor.w.plist")
        chmod(h.fx.root.appending(path: "Library/LaunchDaemons/com.vendor.w.plist").path(percentEncoded: false), 0o666)
        try h.job(at: "/Library/LaunchDaemons/com.vendor.l.plist")
        try h.fx.hardlink("elsewhere-name", to: "Library/LaunchDaemons/com.vendor.l.plist")
        let open = h.item("/Library/LaunchDaemons/com.vendor.w.plist", .launchdPlist)
        let linked = h.item("/Library/LaunchDaemons/com.vendor.l.plist", .launchdPlist)
        let trashedOpen = try h.trash(open)
        let trashedLinked = try h.trash(linked)

        #expect(h.restore(open, from: trashedOpen)?.reason == HelperReason.notRoots)
        #expect(h.restore(linked, from: trashedLinked)?.reason == HelperReason.notRoots)
        #expect(h.names(in: "Library/LaunchDaemons").isEmpty)
        #expect(h.names(in: "Users/me/.Trash") == ["com.vendor.l.plist", "com.vendor.w.plist"])
    }

    @Test func anAppBundleIsRenamedBackAsItIs() throws {
        let h = try HelperHarness()
        try h.fx.file("Applications/Vendor.app/Contents/MacOS/Vendor", bytes: 5_000, fill: 3)
        let item = h.item("/Applications/Vendor.app", .appBundle)
        let trashed = try h.trash(item)

        let result = h.restore(item, from: trashed)

        #expect(result?.outcome == .done)
        #expect(h.bytes("Applications/Vendor.app/Contents/MacOS/Vendor") == Data(repeating: 3, count: 5_000))
        #expect(h.inode("Applications/Vendor.app") == item.inode)
        #expect(h.names(in: "Users/me/.Trash").isEmpty)
    }

    @Test func restoreNeverOverwritesWhatIsAtTheOriginalPath() throws {
        let h = try HelperHarness()
        try h.fx.file("Applications/Vendor.app/Contents/Info.plist", bytes: 10, fill: 1)
        let item = h.item("/Applications/Vendor.app", .appBundle)
        let trashed = try h.trash(item)
        try h.fx.file("Applications/Vendor.app/Contents/Info.plist", bytes: 10, fill: 2)

        let result = h.restore(item, from: trashed)

        #expect(result?.outcome == .refused)
        #expect(result?.reason == HelperReason.destinationExists)
        #expect(h.bytes("Applications/Vendor.app/Contents/Info.plist") == Data(repeating: 2, count: 10))
        #expect(h.inode(h.relative(trashed)) == item.inode)
    }

    @Test func restoreChecksTheTrashedItemsIdentity() throws {
        let h = try HelperHarness()
        try h.fx.file("Applications/Vendor.app/Contents/Info.plist", bytes: 10)
        let item = h.item("/Applications/Vendor.app", .appBundle)
        let trashed = try h.trash(item)
        try h.fx.symlink("Users/me/.Trash/Link.app", to: "Vendor.app")
        let other = HelperPath(path: item.path, kind: .appBundle, inode: item.inode + 1)
        let link = HelperPath(path: "/Applications/Link.app", kind: .appBundle, inode: h.inode("Users/me/.Trash/Link.app"))
        let gone = HelperPath(path: "/Applications/Gone.app", kind: .appBundle, inode: 1)

        #expect(h.restore(other, from: trashed)?.reason == HelperReason.changedSinceScan)
        #expect(h.restore(link, from: "\(trashPath)/Link.app")?.reason == HelperReason.symbolicLink)
        #expect(h.restore(gone, from: "\(trashPath)/Gone.app")?.outcome == .vanished)
        #expect(h.inode(h.relative(trashed)) == item.inode)
        #expect(!h.fx.exists("Applications/Vendor.app"))
    }

    @Test func restoreNeedsTheOriginalFolderToStillBeThere() throws {
        let h = try HelperHarness()
        try h.fx.file("Applications/Tools/Vendor.app/Contents/Info.plist", bytes: 10)
        let item = h.item("/Applications/Tools/Vendor.app", .appBundle)
        let trashed = try h.trash(item)
        try FileManager.default.removeItem(at: h.fx.root.appending(path: "Applications/Tools"))

        let result = h.restore(item, from: trashed)

        #expect(result?.outcome == .refused)
        #expect(result?.reason == HelperReason.destinationFolderMissing)
        #expect(h.inode(h.relative(trashed)) == item.inode)
    }

    @Test func anItemLeftInStagingIsPickedUpByTheNextRestore() throws {
        let h = try HelperHarness()
        try h.job()
        let item = h.item(plistPath, .launchdPlist)
        let trashed = try h.trash(item)
        try h.stage(trashed, inode: item.inode)

        let result = h.restore(item, from: trashed)

        #expect(result?.outcome == .done)
        #expect(h.inode("Library/LaunchDaemons/com.vendor.d.plist") == item.inode)
        #expect(h.names(in: "\(stateFolder)/staging").isEmpty)
    }

    @Test func aRefusedItemWhoseTrashNameWasTakenReturnsUnderAFreeNameAndSaysWhere() throws {
        let h = try HelperHarness(systemOwner: 0)
        try h.job()
        let item = h.item(plistPath, .launchdPlist)
        let trashed = try h.trash(item)
        try h.stage(trashed, inode: item.inode)
        try h.fx.file("Users/me/.Trash/com.vendor.d.plist", bytes: 5)   // another item took the name meanwhile

        let result = h.restore(item, from: trashed)

        #expect(result?.outcome == .refused)
        #expect(result?.reason == HelperReason.notRoots)
        #expect(result?.trashedPath == "/Users/me/.Trash/com.vendor.d 1.plist")
        #expect(h.inode("Users/me/.Trash/com.vendor.d 1.plist") == item.inode)
        #expect(h.names(in: "\(stateFolder)/staging").isEmpty)
    }

    @Test func aStateFolderOthersCanEnterFailsClosed() throws {
        let h = try HelperHarness()
        try h.fx.file("Applications/Vendor.app/Contents/Info.plist", bytes: 10)
        let item = h.item("/Applications/Vendor.app", .appBundle)
        let trashed = try h.trash(item)
        try h.fx.dir(stateFolder)
        chmod(h.fx.root.appending(path: stateFolder).path(percentEncoded: false), 0o755)

        let result = h.restore(item, from: trashed)

        #expect(result?.outcome == .failed)
        #expect(h.inode(h.relative(trashed)) == item.inode)
        #expect(!h.fx.exists("Applications/Vendor.app"))
    }

    @Test func aRequestOutsideTheRulesIsRefusedAsAWhole() throws {
        let h = try HelperHarness()
        let item = HelperPath(path: "/Library/Caches/com.vendor.cache", kind: .systemCacheEntry, inode: 1)

        let outcome = h.ops.restore(item: item, trashedPath: "\(trashPath)/com.vendor.cache", ownerUID: h.uid, trashPath: trashPath)

        guard case .refused = outcome else { Issue.record("expected a whole-request refusal, got \(outcome)"); return }
    }
}

/// A helper that answers `restore` with one scripted outcome and records what it was asked.
private final class RestoreStub: PrivilegedRunning, Sendable {
    let enabled: Bool
    let outcome: HelperReply.Outcome
    let requests = Mutex<[HelperRequest]>([])

    init(enabled: Bool = true, outcome: HelperReply.Outcome) {
        self.enabled = enabled
        self.outcome = outcome
    }

    func status() async -> HelperStatus { enabled ? .enabled : .notRegistered }
    func register() async -> HelperStatus { .requiresApproval }
    func unregister() async -> HelperStatus { .notRegistered }
    func openApprovalSettings() async {}
    func perform(_ request: HelperRequest) async -> HelperReply.Outcome {
        requests.withLock { $0.append(request) }
        return outcome
    }
}

@Suite struct HelperPutBackTests {
    private static let trashed = "/Users/me/.Trash/com.vendor.d.plist"

    private func engine(_ helper: (any PrivilegedRunning)?) throws -> (DisposalEngine, Fixture) {
        let made = try engineAndLog(helper)
        return (made.engine, made.fixture)
    }

    private func engineAndLog(_ helper: (any PrivilegedRunning)?) throws -> (engine: DisposalEngine, log: JSONLDeletionLog, fixture: Fixture) {
        let fx = try Fixture()
        let policy = SafetyPolicy(environment: fx.environment(), catalog: RootCatalog(junkRoots: [:]))
        let log = JSONLDeletionLog(directory: fx.root.appending(path: "logs"))
        return (DisposalEngine(policy: policy, ignoreStore: InMemoryIgnoreStore(), log: log, privileged: helper), log, fx)
    }

    private func record(path: String = plistPath, trashedPath: String? = HelperPutBackTests.trashed) -> DeletionRecord {
        let fingerprint = Fingerprint(fsid: 1, inode: 42, fileType: UInt16(S_IFREG), allocatedBytes: 4096, mtimeNanoseconds: 0,
                                      linkCount: 1, ownerUID: 0, flags: 0, birthtimeNanoseconds: 0)
        return DeletionRecord(ts: Date(), runID: UUID(), phase: .result, module: .applications,
                              origin: .application(bundleID: "com.vendor.app", kind: .launchDaemon), path: path,
                              fingerprint: fingerprint, bytes: 4096, method: .moveToTrash, outcome: .trashed, trashedPath: trashedPath)
    }

    private func done(_ path: String = plistPath) -> HelperReply.Outcome { .items([HelperItemResult(path: path, outcome: .done)]) }

    @Test func aSystemItemGoesBackThroughTheHelperWithTheRecordedIdentity() async throws {
        let helper = RestoreStub(outcome: done())
        let (engine, _) = try engine(helper)

        let url = try await engine.putBack(record())

        #expect(url.path(percentEncoded: false) == plistPath)
        let expected = HelperRequest.restore(item: HelperPath(path: plistPath, kind: .launchdPlist, inode: 42),
                                             trashedPath: Self.trashed, ownerUID: getuid(), trashPath: trashPath)
        #expect(helper.requests.withLock { $0 } == [expected])
    }

    @Test func aSystemItemWithoutAnEnabledHelperNeedsTheAdministrator() async throws {
        let (noHelper, _) = try engine(nil)
        let (offHelper, _) = try engine(RestoreStub(enabled: false, outcome: done()))

        await #expect(throws: GlintError.needsAdministrator(path: plistPath)) { try await noHelper.putBack(record()) }
        await #expect(throws: GlintError.needsAdministrator(path: plistPath)) { try await offHelper.putBack(record()) }
    }

    @Test func theDaemonsWordsBecomeErrorsTheHistoryScreenCanExplain() async throws {
        func error(for reply: HelperReply.Outcome) async throws -> GlintError? {
            let (engine, _) = try engine(RestoreStub(outcome: reply))
            do { _ = try await engine.putBack(record()); return nil } catch { return error }
        }
        func item(_ outcome: HelperItemResult.Outcome, _ reason: String? = nil) -> HelperReply.Outcome {
            .items([HelperItemResult(path: plistPath, outcome: outcome, reason: reason)])
        }
        let unvouched = GlintError.blockedBySafetyPolicy(path: Self.trashed, refusal: .changed(DisposalEngine.trashContents))

        for reason in [HelperReason.notRoots, HelperReason.changedSinceScan, HelperReason.symbolicLink, HelperReason.notAFile, HelperReason.notABundle] {
            #expect(try await error(for: item(.refused, reason)) == unvouched, "\(reason)")
        }
        #expect(try await error(for: item(.refused, HelperReason.programNotRoots))
            == .blockedBySafetyPolicy(path: Self.trashed, refusal: .changed(DisposalEngine.jobProgram)))
        #expect(try await error(for: item(.refused, HelperReason.destinationExists)) == .permissionDenied(path: plistPath, posixCode: EEXIST))
        #expect(try await error(for: item(.refused, HelperReason.destinationFolderMissing)) == .notFound(path: "/Library/LaunchDaemons"))
        #expect(try await error(for: item(.vanished)) == .notFound(path: Self.trashed))
        #expect(try await error(for: item(.refused, HelperReason.unreadableJob)) == unvouched)
        #expect(try await error(for: item(.failed, "stage: Operation not permitted")) == .toolFailed(command: "helper restore", status: -1, stderr: "stage: Operation not permitted"))
        // No answer about the item is told apart from an answer that failed: the app keeps its own error for the first.
        #expect(try await error(for: .failed(reason: "no reply from the helper", exitStatus: nil))
            == .toolFailed(command: DisposalEngine.helperNoAnswerCommand, status: -1, stderr: "no reply from the helper"))
        #expect(try await error(for: .items([])) == .toolFailed(command: DisposalEngine.helperNoAnswerCommand, status: -1, stderr: "no result for the item"))
        #expect(try await error(for: .refused(reason: "not a user's Trash")) == .blockedBySafetyPolicy(path: Self.trashed, refusal: .privilegedTargetNotAllowed))
    }

    @Test func aRefusedItemThatCameBackUnderAnotherNameIsOnRecordThere() async throws {
        let moved = "/Users/me/.Trash/com.vendor.d 1.plist"
        let reply = HelperReply.Outcome.items([HelperItemResult(path: plistPath, outcome: .refused, trashedPath: moved, reason: HelperReason.notRoots)])
        let made = try engineAndLog(RestoreStub(outcome: reply))
        let original = record()

        await #expect(throws: GlintError.self) { try await made.engine.putBack(original) }

        let latest = try #require(await made.log.recent(days: 1).last)
        #expect(latest.trashedPath == moved)
        #expect(latest.path == plistPath && latest.runID == original.runID && latest.phase == .result && latest.outcome == .trashed)
    }

    @Test func onlyWhatTheHelperTrashesHasAHelperRouteBack() {
        #expect(DisposalEngine.helperRestoreKind(of: "/Applications/Vendor.app") == .appBundle)
        #expect(DisposalEngine.helperRestoreKind(of: plistPath) == .launchdPlist)
        #expect(DisposalEngine.helperRestoreKind(of: "/Library/PrivilegedHelperTools/com.vendor.tool") == .privilegedHelper)
        #expect(DisposalEngine.helperRestoreKind(of: "/Users/me/Documents/a.txt") == nil)
        #expect(DisposalEngine.helperRestoreKind(of: "/Library/LaunchDaemons/com.apple.x.plist") == nil)
        #expect(DisposalEngine.helperRestoreKind(of: "/Library/Caches/com.vendor.cache") == nil)
    }

    @Test func theHelperIsAskedOnlyAfterTheAppsOwnRenameWasDenied() {
        let denied = GlintError.permissionDenied(path: "/Users/me/.Trash/Vendor.app", posixCode: EPERM)
        let exists = GlintError.permissionDenied(path: "/Applications/Vendor.app", posixCode: EEXIST)

        #expect(DisposalEngine.helperShouldRetry(after: denied))
        #expect(DisposalEngine.helperShouldRetry(after: .permissionDenied(path: "/x", posixCode: EACCES)))
        #expect(!DisposalEngine.helperShouldRetry(after: exists))
        #expect(!DisposalEngine.helperShouldRetry(after: .notFound(path: "/x")))
    }
}
