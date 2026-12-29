import Foundation
@testable import GlintCore
import Synchronization
import Testing

/// The judgement of a classic login item's target, and the live ToolRunner's listing and unregister command behind
/// 정리's broken login items (review of 2026-11-25: these paths were only reached through the fakes' one no-URL
/// entry). The classic list is a stub; nothing touches LaunchServices.
@Suite struct ClassicLoginItemToolTests {
    /// The classic list as a value: nil models a list LaunchServices will not give.
    final class ListStub: ClassicLoginItemAccess, Sendable {
        let entries: Mutex<[ClassicLoginItem]?>
        let removeError: GlintError?
        let removed = Mutex<[UInt32]>([])

        init(_ entries: [ClassicLoginItem]?, removeError: GlintError? = nil) {
            self.entries = Mutex(entries)
            self.removeError = removeError
        }

        func list() -> [ClassicLoginItem]? { entries.withLock { $0 } }

        func remove(_ item: ClassicLoginItem, accepting: (URL?) -> Bool) -> Result<Void, GlintError> {
            if let removeError { return .failure(removeError) }
            return entries.withLock { list in
                guard let index = list?.firstIndex(where: { $0.itemID == item.itemID && accepting($0.url) }) else {
                    return .failure(.notFound(path: item.name))
                }
                list?.remove(at: index)
                removed.withLock { $0.append(item.itemID) }
                return .success(())
            }
        }
    }

    static let present = "/Applications/Present.app"
    static let unplugged = "/Volumes/Backup/Apps/Away.app"
    static let unreadable = "/Applications/Unreadable.app"

    /// Present.app exists; Unreadable.app cannot be told; the Backup volume is not mounted; everything else is gone.
    static let probe = ClassicLoginItemTarget.Probe(
        exists: { path in path == unreadable ? nil : path == present },
        isVolumeMounted: { path in !path.hasPrefix("/Volumes/Backup") })

    static func entry(_ id: UInt32, _ name: String, _ path: String?) -> ClassicLoginItem {
        ClassicLoginItem(itemID: id, name: name, url: path.map { URL(filePath: $0, directoryHint: .isDirectory) })
    }

    static let gone = entry(1, "Gone", "/Applications/Gone.app")
    static let noURL = entry(2, "No URL", nil)
    static let entries = [gone, noURL, entry(3, "Present", present), entry(4, "Away", unplugged), entry(5, "Unreadable", unreadable)]

    private func runner(_ stub: ListStub) -> ToolRunner {
        ToolRunner(allowDestructiveInTests: true, classic: stub, targetProbe: Self.probe)
    }

    // MARK: Judgement

    @Test func anEntryIsBrokenOnlyWhenItsTargetIsKnownToBeGone() {
        // Act
        let states = Self.entries.map { ClassicLoginItemTarget.state(of: $0, probe: Self.probe) }
        let web = ClassicLoginItem(itemID: 9, name: "Web", url: URL(string: "https://example.com/App.app"))

        // Assert: gone on a mounted disk, no URL, present, on an unplugged disk, unreadable
        #expect(states == [.gone, .gone, .present, .unknown, .unknown])
        #expect(ClassicLoginItemTarget.state(of: web, probe: Self.probe) == .unknown)
        #expect(Self.entries.filter { ClassicLoginItemTarget.isBroken($0, probe: Self.probe) }.map(\.itemID) == [1, 2])
        #expect(ClassicLoginItemTarget.programExists(Self.entries[3], probe: Self.probe) == nil)
    }

    @Test func aRowCarriesItsEntryThereAndBack() {
        // Arrange: a name with a slash and a path that needs percent encoding
        let odd = Self.entry(7, "앱 / 도우미", "/Applications/한글 앱.app")

        // Act
        let row = ClassicLoginItemTarget.row(odd)
        let back = ClassicLoginItemTarget.item(from: row)

        // Assert
        #expect(back == odd)
        #expect(ClassicLoginItemTarget.command(for: row) == .unregisterClassicLoginItem(itemID: 7, url: odd.url))
        #expect(ClassicLoginItemTarget.pointedPath(of: row) == "/Applications/한글 앱.app")
        #expect(ClassicLoginItemTarget.pointedPath(of: ClassicLoginItemTarget.row(Self.noURL)) == nil)
    }

    // MARK: Listing

    @Test func theListingKeepsOnlyTheBrokenEntries() async throws {
        // Act
        let rows = try await runner(ListStub(Self.entries)).list(.brokenLoginItems)

        // Assert
        #expect(rows.map(\.id) == ["1", "2"])
    }

    @Test func aListThatCannotBeReadIsAFailedListingNotAnEmptyOne() async {
        // Arrange
        let tools = runner(ListStub(nil))

        // Act / Assert
        await #expect(throws: GlintError.self) { _ = try await tools.list(.brokenLoginItems) }
    }

    // MARK: Unregister

    @Test func anEntryThatIsStillBrokenIsUnregistered() async {
        // Arrange
        let stub = ListStub(Self.entries)

        // Act
        let result = await runner(stub).run(.unregisterClassicLoginItem(itemID: 1, url: Self.gone.url))

        // Assert
        #expect(result.exitStatus == 0)
        #expect(stub.removed.withLock { $0 } == [1])
    }

    @Test(arguments: [UInt32(3), 4, 5, 99])
    func anEntryThatIsNotBrokenNowOrNotListedIsLeftAlone(id: UInt32) async {
        // Arrange: present, on an unplugged disk, unreadable, and an id the list does not hold
        let stub = ListStub(Self.entries)
        let url = Self.entries.first { $0.itemID == id }?.url

        // Act
        let result = await runner(stub).run(.unregisterClassicLoginItem(itemID: id, url: url))

        // Assert
        #expect(result.exitStatus == ToolRunner.Status.changedSinceReview)
        #expect(stub.removed.withLock { $0 }.isEmpty)
    }

    @Test func anIdThatNowBelongsToAnotherURLIsLeftAlone() async {
        // Arrange: the plan named entry 1 at another place than the list holds now
        let stub = ListStub(Self.entries)

        // Act
        let result = await runner(stub).run(.unregisterClassicLoginItem(itemID: 1, url: URL(filePath: "/Applications/Other.app")))

        // Assert
        #expect(result.exitStatus == ToolRunner.Status.changedSinceReview)
        #expect(stub.removed.withLock { $0 }.isEmpty)
    }

    @Test func aListThatCannotBeReadAtRunTimeIsAFailureNotAChangedEntry() async {
        // Act
        let result = await runner(ListStub(nil)).run(.unregisterClassicLoginItem(itemID: 1, url: Self.gone.url))

        // Assert: "LaunchServices did not answer" must not read as "no longer broken"
        #expect(result.exitStatus == ToolRunner.Status.launchFailed)
    }

    @Test func aFailedRemoveIsAFailureWithABoundedMessage() async {
        // Arrange: an error text far beyond the limit, in a script whose characters take three bytes each
        let long = String(repeating: "가", count: 3_000)
        let stub = ListStub(Self.entries, removeError: .toolFailed(command: "LSSharedFileListItemRemove", status: -50, stderr: long))

        // Act
        let result = await runner(stub).run(.unregisterClassicLoginItem(itemID: 1, url: Self.gone.url))

        // Assert
        #expect(result.exitStatus != 0 && result.exitStatus != ToolRunner.Status.changedSinceReview)
        #expect(result.stderrTail.utf8.count <= ToolRunner.stderrTailLimit)
    }

    // MARK: Through the disposal engine

    /// Answers every command with one exit status.
    final class FixedTools: ToolRunning, Sendable {
        let status: Int32
        init(status: Int32) { self.status = status }
        func preview(_ command: ToolCommand) async throws(GlintError) -> ToolPreview { ToolPreview(command: command, affectedItems: []) }
        func run(_ command: ToolCommand) async -> ToolResult {
            ToolResult(command: command, exitStatus: status, stderrTail: "skipped: no longer listed as broken", durationSeconds: 0)
        }
        func list(_ listing: ToolListing) async throws(GlintError) -> [SimulatorDevice] { [] }
        func launchdJobPlistPath(domain: LaunchdDomain, label: String) async -> String? { nil }
        func launchdDomainState(_ domain: LaunchdDomain) async -> LaunchdDomainState { LaunchdDomainState() }
    }

    private func dispose(toolStatus: Int32) async throws -> DisposalItemResult {
        let fx = try Fixture()
        try fx.dir("home")
        let definition = try #require(GlintJunkCatalog.catalog.first { $0.id == GlintJunkCatalog.brokenLoginItemsID })
        let candidate = JunkScanner.folderlessToolCandidate(definition, row: ClassicLoginItemTarget.row(Self.noURL))
        let policy = SafetyPolicy(environment: fx.environment(), catalog: RootCatalog(junkRoots: [:]))
        let engine = DisposalEngine(policy: policy, ignoreStore: InMemoryIgnoreStore(),
                                    log: JSONLDeletionLog(directory: fx.root.appending(path: "logs")), tools: FixedTools(status: toolStatus))
        let plan = await engine.plan([candidate], module: .cleanup, settings: DisposalSettings())
        var results: [DisposalItemResult] = []
        for await event in engine.execute(plan) { if case .item(let r) = event { results.append(r) } }
        return try #require(results.first)
    }

    @Test func anEntryTheToolLeftAloneIsSkippedNotFailed() async throws {
        // Act: the runner declined because the entry is not broken any more (or the plan ran twice)
        let result = try await dispose(toolStatus: ToolRunner.Status.changedSinceReview)

        // Assert
        #expect(result.outcome == .skipped)
    }

    @Test func aToolThatFailedIsStillAFailure() async throws {
        // Act
        let result = try await dispose(toolStatus: ToolRunner.Status.launchFailed)

        // Assert
        #expect(result.outcome == .failed)
    }
}
