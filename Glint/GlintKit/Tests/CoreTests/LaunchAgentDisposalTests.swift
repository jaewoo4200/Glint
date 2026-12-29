import Foundation
@testable import GlintCore
import Synchronization
import Testing

/// 정리's broken user LaunchAgents: the job is booted out (only when launchd runs it from this very plist) before the
/// plist goes to the Trash, and put back when the Trash step fails. The Trash step is a stub: nothing reaches ~/.Trash.
@Suite struct LaunchAgentDisposalTests {
    enum Call: Hashable {
        case print(String)          // launchctl print gui/<uid>/<label>
        case bootout(String)        // label
        case bootstrap(String)      // plist path
        case trash(String)          // leaf name handed to the Trash
    }

    /// One ordered call list shared by the tool runner and the Trash stub.
    final class Calls: Sendable {
        let list = Mutex<[Call]>([])
        func append(_ call: Call) { list.withLock { $0.append(call) } }
        var all: [Call] { list.withLock { $0 } }
    }

    final class SequenceTools: ToolRunning, Sendable {
        let calls: Calls
        let loadedFrom: String?
        let bootoutStatus: Int32
        let bootstrapStatus: Int32
        init(calls: Calls, loadedFrom: String?, bootoutStatus: Int32 = 0, bootstrapStatus: Int32 = 0) {
            self.calls = calls
            self.loadedFrom = loadedFrom
            self.bootoutStatus = bootoutStatus
            self.bootstrapStatus = bootstrapStatus
        }
        func preview(_ command: ToolCommand) async throws(GlintError) -> ToolPreview { ToolPreview(command: command, affectedItems: []) }
        func run(_ command: ToolCommand) async -> ToolResult {
            var status: Int32 = 0
            switch command {
            case .launchctlBootout(_, let label):
                calls.append(.bootout(label))
                status = bootoutStatus
            case .launchctlBootstrap(_, let plist):
                calls.append(.bootstrap(plist))
                status = bootstrapStatus
            default:
                Issue.record("unexpected command \(command)")
            }
            return ToolResult(command: command, exitStatus: status, stderrTail: status == 0 ? "" : "Input/output error", durationSeconds: 0)
        }
        func list(_ listing: ToolListing) async throws(GlintError) -> [SimulatorDevice] { [] }
        func launchdJobPlistPath(domain: LaunchdDomain, label: String) async -> String? {
            calls.append(.print(domain == .gui(uid: LaunchAgentDisposalTests.uid) ? label : "wrong domain"))
            return loadedFrom
        }
        func launchdDomainState(_ domain: LaunchdDomain) async -> LaunchdDomainState { LaunchdDomainState() }
    }

    static let uid: UInt32 = 501
    static let label = "com.gone.agent"
    static let category = GlintJunkCatalog.brokenLaunchAgentsID

    struct Harness {
        let fx: Fixture
        let policy: SafetyPolicy
        let log: JSONLDeletionLog
        let calls = Calls()
        let plistPath: String

        init() throws {
            fx = try Fixture()
            let url = fx.root.appending(path: "home/Library/LaunchAgents/\(LaunchAgentDisposalTests.label).plist")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let plist: [String: Any] = ["Label": LaunchAgentDisposalTests.label, "Program": fx.root.appending(path: "gone/agent").path(percentEncoded: false)]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
            plistPath = EngineEnvironment.normalized(url.path(percentEncoded: false))
            policy = SafetyPolicy(environment: fx.environment(),
                                  catalog: RootCatalog(junkRoots: [LaunchAgentDisposalTests.category: ["~/Library/LaunchAgents"]]))
            log = JSONLDeletionLog(directory: fx.root.appending(path: "logs"))
        }

        func candidate() throws -> Candidate {
            let root = try policy.makeRoot(.junk(category: LaunchAgentDisposalTests.category, specIndex: 0)).get()
            return try policy.admit(URL(filePath: plistPath), root: root, origin: .junk(category: LaunchAgentDisposalTests.category),
                                    disposal: .moveToTrash, ignore: .empty()).get()
        }

        /// Runs one plan through an engine whose Trash step is the stub (`trashSucceeds`).
        func run(loadedFrom: String?, bootoutStatus: Int32 = 0, bootstrapStatus: Int32 = 0,
                 trashSucceeds: Bool = true) async throws -> DisposalItemResult {
            let tools = SequenceTools(calls: calls, loadedFrom: loadedFrom, bootoutStatus: bootoutStatus, bootstrapStatus: bootstrapStatus)
            let calls = calls
            let fixtureTrash = fx.root.appending(path: "fixture-trash").path(percentEncoded: false)
            let engine = DisposalEngine(policy: policy, ignoreStore: InMemoryIgnoreStore(), log: log, tools: tools, uid: LaunchAgentDisposalTests.uid,
                                        trash: { target, staging in
                                            calls.append(.trash(target.leaf))
                                            return trashSucceeds
                                                ? .success(Remover.TrashOutcome(trashedPath: fixtureTrash + "/" + target.leaf, stagingName: staging))
                                                : .failure(.trashFailed(code: 513))
                                        })
            let plan = await engine.plan([try candidate()], module: .cleanup, settings: DisposalSettings())
            var results: [DisposalItemResult] = []
            for await event in engine.execute(plan) { if case .item(let r) = event { results.append(r) } }
            return try #require(results.first)
        }
    }

    @Test func aJobLoadedFromThisPlistIsBootedOutBeforeThePlistGoesToTheTrash() async throws {
        // Arrange
        let h = try Harness()
        // Act
        let result = try await h.run(loadedFrom: h.plistPath)
        // Assert
        #expect(h.calls.all == [.print(Self.label), .bootout(Self.label), .trash("\(Self.label).plist")])
        #expect(result.outcome == .trashed)
        let records = await h.log.recent(days: 1)
        #expect(records.map(\.phase).sorted { $0.rawValue < $1.rawValue } == [.intent, .result])
    }

    @Test func aJobLoadedFromAnotherPlistIsNotBootedOut() async throws {
        let h = try Harness()
        let result = try await h.run(loadedFrom: "/Library/LaunchAgents/\(Self.label).plist")
        #expect(h.calls.all == [.print(Self.label), .trash("\(Self.label).plist")])
        #expect(result.outcome == .trashed)
    }

    @Test func aJobThatIsNotLoadedIsNotBootedOut() async throws {
        let h = try Harness()
        let result = try await h.run(loadedFrom: nil)
        #expect(h.calls.all == [.print(Self.label), .trash("\(Self.label).plist")])
        #expect(result.outcome == .trashed)
    }

    @Test func aFailedBootoutFailsTheItemAndKeepsThePlist() async throws {
        let h = try Harness()
        let result = try await h.run(loadedFrom: h.plistPath, bootoutStatus: 5)
        #expect(h.calls.all == [.print(Self.label), .bootout(Self.label)])
        #expect(result.outcome == .failed)
        #expect(result.failure == .error(.toolFailed(command: LaunchdJobControl.bootoutCommand, status: 5, stderr: "Input/output error")))
        #expect(h.fx.exists("home/Library/LaunchAgents/\(Self.label).plist"))
        let resultRecord = try #require(await h.log.recent(days: 1).first { $0.phase == .result })
        #expect(resultRecord.outcome == .failed && resultRecord.error != nil)
    }

    @Test func aTrashFailureAfterTheBootoutBootstrapsTheJobBack() async throws {
        let h = try Harness()
        let result = try await h.run(loadedFrom: h.plistPath, trashSucceeds: false)
        #expect(h.calls.all == [.print(Self.label), .bootout(Self.label), .trash("\(Self.label).plist"), .bootstrap(h.plistPath)])
        #expect(result.outcome == .failed)
    }

    @Test func aJobThatCouldNotBeBootstrappedBackIsReportedAsLeftStopped() async throws {
        // Arrange / Act: booted out, the Trash step fails, and launchctl will not load the job again
        let h = try Harness()
        let result = try await h.run(loadedFrom: h.plistPath, bootstrapStatus: 5, trashSucceeds: false)

        // Assert: the item says the job is stopped, not only that the Trash step failed
        #expect(h.calls.all.last == .bootstrap(h.plistPath))
        #expect(result.outcome == .failed)
        guard case .error(.toolFailed(let command, let status, _))? = result.failure else {
            Issue.record("expected the bootstrap failure, got \(String(describing: result.failure))")
            return
        }
        #expect(command == LaunchdJobControl.bootstrapCommand && status == 5)
        let record = try #require(await h.log.recent(days: 1).first { $0.phase == .result })
        #expect(record.error?.contains(LaunchdJobControl.bootstrapCommand) == true)
    }

    @Test func anAgentWhoseProgramIsBackIsLeftAloneAndItsJobKeepsRunning() async throws {
        // Arrange: scanned as broken, then the app was installed again before the run
        let h = try Harness()
        let candidate = try h.candidate()
        try h.fx.file("gone/agent", bytes: 64)
        #expect(candidate.path == h.plistPath)

        // Act
        let result = try await h.run(loadedFrom: h.plistPath)

        // Assert: no bootout, no Trash step, the plist stays
        #expect(result.outcome == .skipped)
        #expect(h.calls.all.isEmpty)
        #expect(h.fx.exists("home/Library/LaunchAgents/\(Self.label).plist"))
    }

    @Test func anAgentWhoseProgramCanNoLongerBeToldIsLeftAlone() async throws {
        // Arrange: the program's folder cannot be read any more, so "missing" is no longer proven
        let h = try Harness()
        try h.fx.file("gone/agent", bytes: 64)
        let folder = h.fx.canonicalRoot + "/gone"
        #expect(chmod(folder, 0) == 0)
        defer { _ = chmod(folder, 0o755) }

        // Act
        let result = try await h.run(loadedFrom: h.plistPath)

        // Assert: only a plist that is proven broken is booted out and moved
        #expect(result.outcome == .skipped)
        #expect(h.calls.all.isEmpty)
        #expect(h.fx.exists("home/Library/LaunchAgents/\(Self.label).plist"))
    }

    @Test func aTrashFailureWithoutABootoutSendsNoBootstrap() async throws {
        let h = try Harness()
        let result = try await h.run(loadedFrom: nil, trashSucceeds: false)
        #expect(h.calls.all == [.print(Self.label), .trash("\(Self.label).plist")])
        #expect(result.outcome == .failed)
    }

    @Test func onlyTheLaunchAgentCategoryAsksLaunchd() {
        #expect(GlintJunkCatalog.bootsOutLaunchdJob(.junk(category: Self.category)))
        #expect(!GlintJunkCatalog.bootsOutLaunchdJob(.junk(category: "brokenPreferences")))
        #expect(!GlintJunkCatalog.bootsOutLaunchdJob(.application(bundleID: nil, kind: .launchAgent)))
    }
}
