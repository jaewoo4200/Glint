import Foundation
@testable import GlintCore
import Synchronization
import Testing

/// Process control that answers from a table and records what it was asked.
final class StubProcesses: AppProcessControlling, Sendable {
    struct State { var running: [RunningAppInfo]; var quitOutcome: QuitOutcome; var terminated: [Int32] = []; var quitRequests: [URL] = [] }
    let state: Mutex<State>
    init(running: [RunningAppInfo], quitOutcome: QuitOutcome = .quit) {
        state = Mutex(State(running: running, quitOutcome: quitOutcome))
    }
    func runningApps() async -> [RunningAppInfo] { state.withLock { $0.running } }
    func processes(inside bundle: URL) async -> [RunningProcess] {
        [RunningProcess(pid: 4242, executablePath: bundle.appending(path: "Contents/MacOS/Helper").path(percentEncoded: false), uid: getuid())]
    }
    func quit(bundle: URL, timeout: Duration) async -> QuitOutcome {
        state.withLock { s in
            s.quitRequests.append(bundle)
            if s.quitOutcome == .quit { s.running.removeAll { $0.bundleURL == bundle } }
            return s.quitOutcome
        }
    }
    func forceQuit(bundle: URL) async -> QuitOutcome { .quit }
    func terminateHelpers(_ pids: [Int32]) async { state.withLock { $0.terminated += pids } }
}

/// Tools that succeed and remember every command; launchd reports the plists in `loaded`.
final class StubTools: ToolRunning, Sendable {
    let commands = Mutex<[ToolCommand]>([])
    let loaded: [String: String]   // label -> plist path
    let failedBootouts: Set<String>
    init(loaded: [String: String], failedBootouts: Set<String> = []) {
        self.loaded = loaded
        self.failedBootouts = failedBootouts
    }
    func preview(_ command: ToolCommand) async throws(GlintError) -> ToolPreview { ToolPreview(command: command, affectedItems: []) }
    func run(_ command: ToolCommand) async -> ToolResult {
        commands.withLock { $0.append(command) }
        let status: Int32
        if case .pkgutilForget = command { status = ToolRunner.Status.needsAdministrator }
        else if case .launchctlBootout(_, let label) = command, failedBootouts.contains(label) { status = 1 }
        else { status = 0 }
        return ToolResult(command: command, exitStatus: status, stderrTail: "", durationSeconds: 0.01)
    }
    func list(_ listing: ToolListing) async throws(GlintError) -> [SimulatorDevice] { [] }
    func launchdJobPlistPath(domain: LaunchdDomain, label: String) async -> String? { loaded[label] }
    func launchdDomainState(_ domain: LaunchdDomain) async -> LaunchdDomainState { LaunchdDomainState() }
}

@Suite struct UninstallerTests {
    struct Harness {
        let lib: LibraryFixture
        let log: JSONLDeletionLog
        let ignore = InMemoryIgnoreStore()
        let processes: StubProcesses
        let tools: StubTools
        let uninstaller: Uninstaller
        let index: LibraryIndex
        let resources: [AppResource]

        init(running: Bool, quitOutcome: QuitOutcome = .quit, failedBootouts: Set<String> = []) async throws {
            lib = try LibraryFixture()
            log = JSONLDeletionLog(directory: lib.fx.root.appending(path: "logs"))
            // The launch agent also goes through the engine. Keep it inside the fixture,
            // even on a Mac with an available system Trash.
            let agentDirectory = lib.path("home/Library/LaunchAgents")
            let fixtureTrash = try lib.fx.dir("fixture-trash")
            let engine = DisposalEngine(policy: lib.policy, ignoreStore: ignore, log: log, trash: { target, staging in
                guard target.parentPath == agentDirectory, target.leaf == "com.example.alpha.agent.plist"
                else { return .failure(.trashFailed(code: Int(EPERM))) }
                let destination = fixtureTrash.appending(path: target.leaf)
                do {
                    try FileManager.default.moveItem(at: URL(filePath: agentDirectory).appending(path: target.leaf),
                                                     to: destination)
                    return .success(Remover.TrashOutcome(trashedPath: destination.path(percentEncoded: false), stagingName: staging))
                } catch {
                    return .failure(.trashFailed(code: (error as NSError).code))
                }
            })
            let runningApps = running ? [RunningAppInfo(pid: 77, bundleID: "com.example.alpha", localizedName: "Alpha", bundleURL: lib.alpha.url)] : []
            processes = StubProcesses(running: runningApps, quitOutcome: quitOutcome)
            let agent = lib.path("home/Library/LaunchAgents/com.example.alpha.agent.plist")
            tools = StubTools(loaded: ["com.example.alpha.agent": agent], failedBootouts: failedBootouts)
            uninstaller = Uninstaller(policy: lib.policy, environment: lib.fx.environment(), disposal: engine, processes: processes,
                                      tools: tools, log: log, ignoreStore: ignore, privileged: nil,
                                      settings: { DisposalSettings(alwaysTrash: false) }, quitTimeout: .milliseconds(10),
                                      regenerableDisposal: .removePermanently)
            let finder = lib.finder()
            index = try await finder.buildIndex()
            resources = await finder.resources(for: lib.alpha, in: index, catalog: [lib.alpha, lib.beta], ignore: .empty())
        }

        /// Everything uninstall mode preselects except the bundle (the Trash is not used in tests).
        var regenerable: [AppResource] { resources.filter { $0.kind != .bundle && $0.kind.isRegenerable && $0.isPreselected(mode: .uninstall) } }
        func agent() throws -> AppResource {
            try #require(resources.first { $0.kind == .launchAgent && $0.evidence.first?.rule == .launchdProgramInsideBundle })
        }
    }

    @Test func planSortsResourcesIntoDisposalBootoutsAndRefusals() async throws {
        let h = try await Harness(running: true)
        let selection = UninstallSelection(subject: .app(h.lib.alpha), resources: h.resources)
        let plan = await h.uninstaller.makePlan([selection], mode: .uninstall)
        #expect(plan.toQuit.map(\.id) == [h.lib.alpha.id])
        #expect(plan.bootouts.map(\.label).sorted() == ["com.example.alpha.agent", "com.other.thing"])
        #expect(plan.privileged.isEmpty && plan.privilegedRoute == nil && plan.receiptsToForget.isEmpty)
        let bundle = try #require(plan.userDisposal.items.first { $0.candidate.id == EngineEnvironment.normalized(h.lib.alpha.url.path(percentEncoded: false)) })
        #expect(bundle.method == .moveToTrash && bundle.candidate.origin == .application(bundleID: "com.example.alpha", kind: .bundle))
        let caches = try #require(plan.userDisposal.items.first { $0.candidate.id == h.lib.path("home/Library/Caches/com.example.alpha") })
        #expect(caches.method == .removePermanently)
        #expect(plan.estimatedBytes == plan.userDisposal.estimatedBytes)
        // Shared and weak resources were selected too (the UI may), but nothing is refused for being weak.
        #expect(plan.userDisposal.refused.isEmpty)

        let reset = await h.uninstaller.makePlan([selection], mode: .reset)
        #expect(!reset.userDisposal.items.contains { $0.candidate.origin == .application(bundleID: "com.example.alpha", kind: .bundle) })
        #expect(reset.bootouts.isEmpty)
        let leftovers = await h.uninstaller.makePlan([selection], mode: .leftovers)
        #expect(leftovers.toQuit.isEmpty)
    }

    @Test func executesInOrderAndReportsWhatHappened() async throws {
        let h = try await Harness(running: true)
        let agent = try h.agent()
        let selection = UninstallSelection(subject: .app(h.lib.alpha), resources: h.regenerable + [agent])
        let plan = await h.uninstaller.makePlan([selection], mode: .uninstall)
        var stages: [UninstallStage] = []
        var report: UninstallReport?
        for await event in h.uninstaller.execute(plan) {
            switch event {
            case .stage(let s): stages.append(s)
            case .finished(let r): report = r
            default: break
            }
        }
        #expect(stages == [.revalidating, .bootingOut, .quitting, .trashing, .rescanning])
        let commands = h.tools.commands.withLock { $0 }
        #expect(commands == [.launchctlBootout(domain: .gui(uid: getuid()), label: "com.example.alpha.agent")])
        #expect(h.processes.state.withLock { $0.quitRequests } == [h.lib.alpha.url])
        #expect(h.processes.state.withLock { $0.terminated } == [4242])
        let r = try #require(report)
        #expect(r.completedApps == [h.lib.alpha.id] && r.skippedApps.isEmpty)
        #expect(plan.userDisposal.refused.isEmpty)
        let results = r.disposal.results
        for result in results {
            #expect(result.failure == nil)
            #expect(result.historyWriteFailed != true)
        }
        let removed = results.filter { $0.outcome == .removed }.map(\.path)
        #expect(removed.sorted() == h.regenerable.map(\.id).sorted())
        #expect(results.filter { $0.outcome == .trashed }.map(\.path) == [agent.id])
        #expect(h.lib.fx.exists("fixture-trash/com.example.alpha.agent.plist"))
        #expect(!FileManager.default.fileExists(atPath: agent.id))
        #expect(r.notes == [UninstallToken.openLoginItemsSettings])
        #expect(!h.lib.fx.exists("home/Library/Caches/com.example.alpha"))
        #expect(h.lib.fx.exists("home/Library/Caches/com.example.alpha.beta"))   // Beta's cache untouched
    }

    @Test func aFailedBootoutKeepsTheWholeAppWithoutQuittingOrBootstrappingTheFailedJob() async throws {
        let h = try await Harness(running: true, failedBootouts: ["com.example.alpha.agent"])
        let agent = try h.agent()
        let plan = await h.uninstaller.makePlan([
            UninstallSelection(subject: .app(h.lib.alpha), resources: h.regenerable + [agent])
        ], mode: .uninstall)
        var report: UninstallReport?
        for await event in h.uninstaller.execute(plan) {
            if case .finished(let value) = event { report = value }
        }
        let result = try #require(report)
        #expect(result.skippedApps.map(\.reason) == [UninstallToken.bootoutFailed])
        #expect(result.completedApps.isEmpty && result.disposal.results.isEmpty)
        #expect(h.processes.state.withLock { $0.quitRequests.isEmpty && $0.terminated.isEmpty })
        #expect(h.tools.commands.withLock { $0 } == [.launchctlBootout(domain: .gui(uid: getuid()), label: "com.example.alpha.agent")])
        #expect(h.lib.fx.exists("home/Library/Caches/com.example.alpha"))
        #expect(FileManager.default.fileExists(atPath: agent.id))
    }

    @Test func anAppThatWillNotQuitIsSkippedAndItsJobsComeBack() async throws {
        let h = try await Harness(running: true, quitOutcome: .timedOut)
        let agent = try h.agent()
        let selection = UninstallSelection(subject: .app(h.lib.alpha), resources: h.regenerable + [agent])
        let plan = await h.uninstaller.makePlan([selection], mode: .uninstall)
        var skipped: [SkippedApp] = []
        var report: UninstallReport?
        for await event in h.uninstaller.execute(plan) {
            if case .appSkipped(let s) = event { skipped.append(s) }
            if case .finished(let r) = event { report = r }
        }
        #expect(skipped.map(\.reason) == [UninstallToken.quitTimedOut])
        let commands = h.tools.commands.withLock { $0 }
        #expect(commands.count == 2)
        if case .launchctlBootstrap(_, let path) = commands[1] { #expect(path == agent.id) } else { Issue.record("no bootstrap") }
        #expect(report?.completedApps.isEmpty == true && report?.disposal.results.isEmpty == true)
        #expect(h.lib.fx.exists("home/Library/Caches/com.example.alpha"))
    }

    @Test func privilegedItemsWithoutARouteSkipTheWholeApp() async throws {
        let h = try await Harness(running: false)
        var plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.regenerable)], mode: .uninstall)
        let bundle = h.resources[0]
        let root = try h.lib.policy.makeRoot(.appFolder(.userApplications)).get()
        let candidate = try #require(h.uninstaller.privilegedCandidate(bundle, root: root, origin: .application(bundleID: "com.example.alpha", kind: .bundle)))
        plan.privileged = [PrivilegedItem(appID: h.lib.alpha.id, candidate: candidate, kind: .appBundle)]
        var skipped: [SkippedApp] = []
        var report: UninstallReport?
        for await event in h.uninstaller.execute(plan) {
            if case .appSkipped(let s) = event { skipped.append(s) }
            if case .finished(let r) = event { report = r }
        }
        #expect(skipped.map(\.reason) == [UninstallToken.privilegedUnavailable])
        #expect(report?.disposal.results.isEmpty == true)
        #expect(h.lib.fx.exists("home/Library/Caches/com.example.alpha"))
    }

    @Test func privilegedKindsAreAllowListed() throws {
        let fx = try Fixture()
        try fx.dir("home/Applications")
        let policy = SafetyPolicy(environment: fx.environment())
        let home = fx.environment().homePath
        let userRoot = try policy.makeRoot(.appFolder(.userApplications)).get()
        func resource(_ path: String, _ kind: ResourceKind, _ location: LibraryLocation?) -> AppResource {
            AppResource(id: path, url: URL(filePath: path), kind: kind, location: location, score: 100, evidence: [], sharedWith: [], needsAdmin: true, tccProtected: false)
        }
        // Only /Applications bundles at depth <= 2 qualify; the user's folder never needs the route.
        #expect(Uninstaller.privilegedKind(resource(home + "/Applications/X.app", .bundle, nil), root: userRoot) == nil)
        let fakeApplications = AllowedRoot(id: "apps.applications", kind: .appFolder(.applications), canonicalPath: "/Applications",
                                           fingerprint: userRoot.fingerprint, volume: userRoot.volume, isCaseSensitive: false)
        #expect(Uninstaller.privilegedKind(resource("/Applications/X.app", .bundle, nil), root: fakeApplications) == .appBundle)
        #expect(Uninstaller.privilegedKind(resource("/Applications/Utilities/X.app", .bundle, nil), root: fakeApplications) == .appBundle)
        #expect(Uninstaller.privilegedKind(resource("/Applications/A/B/X.app", .bundle, nil), root: fakeApplications) == nil)
        #expect(Uninstaller.privilegedKind(resource("/Library/LaunchDaemons/com.x.plist", .launchDaemon, .localLaunchDaemons), root: fakeApplications) == .launchdPlist)
        #expect(Uninstaller.privilegedKind(resource(home + "/Library/LaunchAgents/com.x.plist", .launchAgent, .userLaunchAgents), root: fakeApplications) == nil)
        #expect(Uninstaller.privilegedKind(resource("/Library/PrivilegedHelperTools/com.x.helper", .privilegedHelper, .privilegedHelperTools), root: fakeApplications) == .privilegedHelper)
        #expect(Uninstaller.privilegedKind(resource("/Library/Application Support/X", .applicationSupport, .localAppSupport), root: fakeApplications) == nil)

        #expect(FinderTrashService.isAllowed(path: "/Applications/X.app", kind: .appBundle))
        #expect(FinderTrashService.isAllowed(path: "/Applications/Utilities/X.app", kind: .appBundle))
        #expect(!FinderTrashService.isAllowed(path: "/Applications/A/B/X.app", kind: .appBundle))
        #expect(!FinderTrashService.isAllowed(path: "/Applications/X.app/Contents", kind: .appBundle))
        #expect(!FinderTrashService.isAllowed(path: home + "/Applications/X.app", kind: .appBundle))
        #expect(FinderTrashService.isAllowed(path: "/Library/LaunchDaemons/com.x.plist", kind: .launchdPlist))
        #expect(!FinderTrashService.isAllowed(path: "/Library/LaunchDaemons/sub/com.x.plist", kind: .launchdPlist))
        #expect(!FinderTrashService.isAllowed(path: "/Library/LaunchDaemons/com.x.plist", kind: .privilegedHelper))
        #expect(Uninstaller.appFolder(containing: URL(filePath: "/Applications/Setapp/X.app"), home: home) == .setapp)
        #expect(Uninstaller.appFolder(containing: URL(filePath: home + "/Applications/X.app"), home: home) == .userApplications)
        #expect(Uninstaller.appFolder(containing: URL(filePath: "/Volumes/X/Y.app"), home: home) == nil)
    }
}
