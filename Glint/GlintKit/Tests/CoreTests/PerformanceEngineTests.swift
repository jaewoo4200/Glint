import Foundation
@testable import GlintCore
import Synchronization
import Testing

/// Performance engine: the login-item deny list, the login-items engine on a fixture (scan, plan, execute with a
/// recording tool runner and a recording disposal), the maintenance scanner and the launchctl parsers.
@Suite struct PerformanceEngineTests {
    // MARK: Stubs

    /// launchctl / tmutil without a process: `loaded` is what `launchctl print gui/<uid>/<label>` would report.
    final class PerfTools: ToolRunning, Sendable {
        let commands = Mutex<[ToolCommand]>([])
        let loaded: Mutex<[String: String]>
        let running: Set<String>
        let disabled: Set<String>
        let enabled: Set<String>
        let snapshots: [String]
        let failingBootouts: Set<String>
        let listingFails: Bool

        init(loaded: [String: String] = [:], running: Set<String> = [], disabled: Set<String> = [], enabled: Set<String> = [],
             snapshots: [String] = [], failingBootouts: Set<String> = [], listingFails: Bool = false) {
            self.loaded = Mutex(loaded)
            self.running = running
            self.disabled = disabled
            self.enabled = enabled
            self.snapshots = snapshots
            self.failingBootouts = failingBootouts
            self.listingFails = listingFails
        }

        func preview(_ command: ToolCommand) async throws(GlintError) -> ToolPreview {
            if listingFails { throw GlintError.toolFailed(command: "tmutil", status: 1, stderr: "listing failed") }
            if case .tmutilDeleteLocalSnapshot(let date) = command {
                return ToolPreview(command: command, affectedItems: snapshots.contains(date) ? ["com.apple.TimeMachine.\(date).local"] : [])
            }
            return ToolPreview(command: command, affectedItems: [])
        }

        func run(_ command: ToolCommand) async -> ToolResult {
            commands.withLock { $0.append(command) }
            var status: Int32 = 0
            if case .launchctlBootout(_, let label) = command, failingBootouts.contains(label) { status = 1 }
            if case .tmutilDeleteLocalSnapshot(let date) = command, !snapshots.contains(date) { status = ToolRunner.Status.changedSinceReview }
            return ToolResult(command: command, exitStatus: status, stderrTail: status == 0 ? "" : "failed", durationSeconds: 0.01)
        }

        func list(_ listing: ToolListing) async throws(GlintError) -> [SimulatorDevice] {
            if listingFails { throw GlintError.toolFailed(command: "tmutil listlocalsnapshots /", status: 1, stderr: "listing failed") }
            guard listing == .localSnapshots else { return [] }
            return snapshots.map { SimulatorDevice(id: $0, name: "com.apple.TimeMachine.\($0).local", runtime: "/", state: "local", isAvailable: true) }
        }

        func launchdJobPlistPath(domain: LaunchdDomain, label: String) async -> String? { loaded.withLock { $0[label] } }

        func launchdDomainState(_ domain: LaunchdDomain) async -> LaunchdDomainState {
            guard case .gui = domain else { return .unreadable }
            var services: [String: LaunchdServiceEntry] = [:]
            for label in loaded.withLock({ Array($0.keys) }) {
                services[label] = LaunchdServiceEntry(label: label, pid: running.contains(label) ? 42 : nil, lastExitStatus: 0)
            }
            for label in running where services[label] == nil { services[label] = LaunchdServiceEntry(label: label, pid: 42) }
            return LaunchdDomainState(services: services, disabled: disabled, enabled: enabled)
        }
    }

    /// Records plans and answers `.trashed` (`.failed(.busy)` for `failing` keys) without touching a file.
    final class RecordingDisposal: Disposing, Sendable {
        let plans = Mutex<[DisposalPlan]>([])
        let executed = Mutex<[DisposalPlan]>([])
        /// Candidate keys whose Trash step fails (set once the fixture's paths are known).
        let failing = Mutex<Set<LocationKey>>([])

        init() {}

        func plan(_ candidates: [Candidate], module: Module, settings: DisposalSettings) async -> DisposalPlan {
            let bytes = candidates.reduce(0) { $0 + $1.allocatedBytes }
            let plan = DisposalPlan(runID: UUID(), module: module, createdAt: Date(),
                                    items: candidates.map { PlannedDisposal(candidate: $0, method: .moveToTrash) },
                                    refused: [], needsAdmin: [], cloudSynced: [], estimatedBytes: bytes, trashBoundBytes: bytes)
            plans.withLock { $0.append(plan) }
            return plan
        }

        func execute(_ plan: DisposalPlan) -> AsyncStream<DisposalEvent> {
            executed.withLock { $0.append(plan) }
            let failing = failing.withLock { $0 }
            return AsyncStream { c in
                c.yield(.started(total: plan.items.count))
                for item in plan.items {
                    let failed = failing.contains(item.id)
                    c.yield(.item(DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path, method: item.method,
                                                     outcome: failed ? .failed : .trashed, freedBytes: 0,
                                                     trashedPath: failed ? nil : "~/.Trash/" + item.candidate.name,
                                                     failure: failed ? .refused(.busy) : nil)))
                }
                c.yield(.finished(DisposalReport(runID: plan.runID, module: plan.module, startedAt: Date(), finishedAt: Date(), results: [],
                                                 freedBytes: 0, trashedBytes: 0)))
                c.finish()
            }
        }

        func waitUntilIdle() async {}
        func putBack(_ record: DeletionRecord) async throws(GlintError) -> URL { throw GlintError.notFound(path: record.path) }
        func reconcile() async -> [DeletionRecord] { [] }
    }

    final class StubClassic: ClassicLoginItemAccess, Sendable {
        let items: [ClassicLoginItem]?
        let removed = Mutex<[UInt32]>([])
        init(items: [ClassicLoginItem]?) { self.items = items }
        func list() -> [ClassicLoginItem]? { items }
        func remove(_ item: ClassicLoginItem, accepting: (URL?) -> Bool) -> Result<Void, GlintError> {
            guard items?.contains(where: { $0.itemID == item.itemID && accepting($0.url) }) == true else {
                return .failure(.notFound(path: item.name))
            }
            removed.withLock { $0.append(item.itemID) }
            return .success(())
        }
    }

    static func plist(_ fx: Fixture, _ relative: String, _ dict: [String: Any]) throws {
        let url = fx.root.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: url)
    }

    /// Six user agents (loaded, not loaded, placeholder, VPN, Apple, loaded from elsewhere), one app bundle with an
    /// SMAppService agent and a login-item helper, two classic items.
    struct Harness {
        let fx: Fixture
        let policy: SafetyPolicy
        let tools: PerfTools
        let disposal: RecordingDisposal
        let classic: StubClassic
        let engine: LoginItemsEngine
        let ignore = InMemoryIgnoreStore()
        let betaURL: URL

        init(tools: PerfTools? = nil, disposal: RecordingDisposal = RecordingDisposal(), withClassic: Bool = true) throws {
            fx = try Fixture()
            betaURL = fx.root.appending(path: "home/Applications/Beta.app", directoryHint: .isDirectory)
            try fx.file("home/Applications/Beta.app/Contents/MacOS/Beta", bytes: 10)
            let beta = betaURL.appending(path: "Contents/MacOS/Beta").path(percentEncoded: false)
            try PerformanceEngineTests.plist(fx, "home/Library/LaunchAgents/com.a.agent.plist", ["Label": "com.a.agent", "ProgramArguments": ["/usr/bin/true"]])
            try PerformanceEngineTests.plist(fx, "home/Library/LaunchAgents/com.b.helper.plist", ["Label": "com.b.helper", "Program": beta])
            try PerformanceEngineTests.plist(fx, "home/Library/LaunchAgents/empty.plist", [:])
            try PerformanceEngineTests.plist(fx, "home/Library/LaunchAgents/io.tailscale.ipn.agent.plist", ["Label": "io.tailscale.ipn.agent", "Program": "/usr/bin/true"])
            try PerformanceEngineTests.plist(fx, "home/Library/LaunchAgents/com.apple.foo.plist", ["Label": "com.apple.foo", "Program": "/usr/bin/true"])
            try PerformanceEngineTests.plist(fx, "home/Library/LaunchAgents/com.c.other.plist", ["Label": "com.c.other", "Program": "/usr/bin/true"])
            try fx.file("home/Library/LaunchAgents/notes.txt", bytes: 10)
            try PerformanceEngineTests.plist(fx, "home/Applications/Beta.app/Contents/Library/LaunchAgents/com.beta.agent.plist",
                                             ["Label": "com.beta.agent", "BundleProgram": "Contents/MacOS/Beta"])
            try PerformanceEngineTests.plist(fx, "home/Applications/Beta.app/Contents/Library/LoginItems/BetaHelper.app/Contents/Info.plist",
                                             ["CFBundleIdentifier": "com.beta.helper"])
            policy = SafetyPolicy(environment: fx.environment())
            let a = EngineEnvironment.normalized(fx.root.appending(path: "home/Library/LaunchAgents/com.a.agent.plist").path(percentEncoded: false))
            self.tools = tools ?? PerfTools(loaded: ["com.a.agent": a, "com.c.other": "/elsewhere/com.c.other.plist"],
                                            running: ["com.a.agent"], enabled: ["com.beta.helper"])
            self.disposal = disposal
            classic = StubClassic(items: withClassic ? [ClassicLoginItem(itemID: 7, name: "Beta", url: betaURL),
                                                        ClassicLoginItem(itemID: 8, name: "Gone", url: nil)] : nil)
            let app = LoginItemRules.AppRef(url: betaURL, name: "Beta", bundleID: "com.beta")
            engine = LoginItemsEngine(environment: fx.environment(), policy: policy, tools: self.tools, disposal: disposal,
                                      ignoreStore: ignore, classic: classic, installedApps: { [app] },
                                      settings: { DisposalSettings() }, uid: 501)
        }

        func path(_ relative: String) -> String {
            EngineEnvironment.normalized(fx.root.appending(path: relative).path(percentEncoded: false))
        }

        func item(_ scan: LoginItemsScan, _ label: String) throws -> LoginItem {
            try #require(scan.items.first { $0.label == label }, "no item \(label)")
        }
    }

    // MARK: Rules

    @Test func denyListProtectsAppleSecurityVPNAndMDM() {
        #expect(LoginItemRules.protection(label: "com.apple.foo") == .apple)
        #expect(LoginItemRules.protection(label: "com.applesauce.updater") == nil)
        #expect(LoginItemRules.protection(label: "io.tailscale.ipn.macsys.login-item-helper") == .vpn)
        #expect(LoginItemRules.protection(label: "com.paloaltonetworks.gp.pangpa") == .vpn)
        #expect(LoginItemRules.protection(label: "com.sample.vpn.agent") == .vpn)          // token rule
        #expect(LoginItemRules.protection(label: "com.crowdstrike.falcon.Agent") == .security)
        #expect(LoginItemRules.protection(label: "com.jamf.management.agent") == .mdm)
        #expect(LoginItemRules.protection(label: "com.foo.bar", bundleIDs: ["com.okta.desktop"]) == .security)
        #expect(LoginItemRules.protection(label: "com.foo.bar", program: "/System/Library/CoreServices/x") == .apple)
        #expect(LoginItemRules.protection(label: "com.foo.bar", program: "/usr/bin/true") == nil)
        #expect(LoginItemRules.protection(label: "com.foo.bar", program: "/Applications/X.app/Contents/MacOS/openvpn-client") == .vpn)
        #expect(LoginItemRules.protection(label: AppPaths.bundleID + ".helper") == .ownApp)
        #expect(LoginItemRules.protection(label: "com.google.keystone.agent") == nil)
    }

    @Test func ownerMatchesProgramInsideBundleThenBundleIDs() {
        let foo = LoginItemRules.AppRef(url: URL(filePath: "/Applications/Foo.app"), name: "Foo", bundleID: "com.foo")
        let helper = LoginItemRules.AppRef(url: URL(filePath: "/Applications/Foo.app/Contents/Helpers/Helper.app"), name: "Helper", bundleID: "com.foo.helper")
        let bar = LoginItemRules.AppRef(url: URL(filePath: "/Applications/Bar.app"), name: "Bar", bundleID: "com.bar")
        let apps = [foo, helper, bar]
        #expect(LoginItemRules.owner(ofLabel: "com.x", program: "/Applications/Foo.app/Contents/MacOS/foo", associated: [], among: apps)?.name == "Foo")
        #expect(LoginItemRules.owner(ofLabel: "com.x", program: "/Applications/Foo.app/Contents/Helpers/Helper.app/Contents/MacOS/h", associated: [], among: apps)?.name == "Helper")
        #expect(LoginItemRules.owner(ofLabel: "com.x", program: nil, associated: ["com.bar"], among: apps)?.name == "Bar")
        #expect(LoginItemRules.owner(ofLabel: "com.foo.helper.agent", program: nil, associated: [], among: apps)?.name == "Helper")
        #expect(LoginItemRules.owner(ofLabel: "com.foobar.agent", program: nil, associated: [], among: apps) == nil)
    }

    // MARK: Scan

    @Test func scanListsEveryKindWithStateAndActions() async throws {
        let h = try Harness()
        let scan = await h.engine.scan()
        #expect(scan.access[.userLaunchAgent] == .readable && scan.access[.localLaunchAgent] == .absent && scan.classicListAvailable)
        #expect(scan.items(of: .userLaunchAgent).count == 6)
        let a = try h.item(scan, "com.a.agent")
        #expect(a.kind == .userLaunchAgent && a.state == .running && a.isLoadedFromOwnPlist && a.availableActions == [.disable, .remove])
        #expect(a.name == "com.a.agent" && a.program == "/usr/bin/true" && a.programExists == true && a.domain == .gui(uid: 501))
        let b = try h.item(scan, "com.b.helper")
        #expect(b.state == .notLoaded && b.availableActions == [.enable, .remove])
        #expect(b.ownerAppName == "Beta" && b.ownerBundleID == "com.beta" && b.name == "Beta")
        let empty = try h.item(scan, "empty")
        #expect(empty.isPlaceholder && empty.availableActions == [.remove])
        let vpn = try h.item(scan, "io.tailscale.ipn.agent")
        #expect(vpn.protection == .vpn && vpn.availableActions.isEmpty)
        #expect(try h.item(scan, "com.apple.foo").protection == .apple)
        let c = try h.item(scan, "com.c.other")
        #expect(c.state == .loaded && !c.isLoadedFromOwnPlist && c.availableActions == [.remove])

        let services = scan.items(of: .appService)
        #expect(services.map(\.label) == ["com.beta.agent", "com.beta.helper"])
        let agent = try h.item(scan, "com.beta.agent")
        #expect(agent.state == .notLoaded && agent.availableActions.isEmpty && agent.ownerAppName == "Beta")
        #expect(agent.program == h.betaURL.path(percentEncoded: false) + "/Contents/MacOS/Beta")
        #expect(try h.item(scan, "com.beta.helper").state == .loaded)   // registered (enabled), not running

        let classic = scan.items(of: .classicLoginItem)
        #expect(classic.count == 2)
        let beta = try h.item(scan, "Beta")
        #expect(beta.ownerBundleID == "com.beta" && beta.state == .loaded && beta.availableActions == [.remove])
        let gone = try h.item(scan, "Gone")
        #expect(gone.state == .unknown && gone.programExists == false)
        #expect(LoginItemsEngine.classicItem(from: beta) == ClassicLoginItem(itemID: 7, name: "Beta", url: h.betaURL))

        let order = scan.items.map { LoginItem.kindOrder.firstIndex(of: $0.kind)! }
        #expect(order == order.sorted())
        #expect(scan.actionableItems.count == 6)   // a, b, empty, c, Beta, Gone
    }

    @Test func scanWithoutClassicAccessAndWithUnreadableDomain() async throws {
        let h = try Harness(tools: PerfTools(), withClassic: false)
        let scan = await h.engine.scan()
        #expect(!scan.classicListAvailable && scan.items(of: .classicLoginItem).isEmpty && scan.access[.classicLoginItem] == .absent)
        #expect(try h.item(scan, "com.a.agent").state == .notLoaded)
    }

    // MARK: Plan

    @Test func planAppliesDenyListScopeStateAndIgnoreList() async throws {
        let h = try Harness()
        let scan = await h.engine.scan()
        func req(_ label: String, _ action: LoginItemAction) throws -> LoginItemRequest {
            LoginItemRequest(item: try h.item(scan, label), action: action)
        }
        let plan = await h.engine.plan([
            try req("com.a.agent", .disable), try req("com.b.helper", .remove), try req("empty", .remove),
            try req("io.tailscale.ipn.agent", .remove), try req("com.beta.agent", .remove), try req("com.c.other", .disable),
            try req("Beta", .remove), try req("Gone", .remove), try req("com.b.helper", .enable),   // duplicate id: ignored
        ])
        #expect(plan.steps.map(\.item.label) == ["com.a.agent", "com.b.helper", "empty", "Beta", "Gone"])
        let disable = try #require(plan.steps.first { $0.item.label == "com.a.agent" })
        #expect(disable.action == .disable && disable.bootsOut && disable.candidate == nil)
        let remove = try #require(plan.steps.first { $0.item.label == "com.b.helper" })
        #expect(remove.action == .remove && !remove.bootsOut && remove.candidate?.path == h.path("home/Library/LaunchAgents/com.b.helper.plist"))
        #expect(remove.candidate?.origin == .application(bundleID: "com.beta", kind: .launchAgent))
        #expect(remove.candidate?.root.kind == .library(.userLaunchAgents))
        let refusals = Dictionary(plan.refused.map { ($0.item.label, $0.refusal) }, uniquingKeysWith: { a, _ in a })
        #expect(refusals["io.tailscale.ipn.agent"] == .denylisted("io.tailscale.ipn.agent"))
        #expect(refusals["com.beta.agent"] == .privilegedTargetNotAllowed)
        #expect(refusals["com.c.other"] == .changed("state"))
        #expect(plan.refused.count == 3)
        let disposal = try #require(plan.disposal)
        #expect(disposal.module == .performance && disposal.items.count == 2 && plan.runID == disposal.runID)
        #expect(h.disposal.plans.withLock { $0.count } == 1)

        // A loaded item removed: the plan boots it out first.
        let removeLoaded = await h.engine.plan([try req("com.a.agent", .remove)])
        #expect(removeLoaded.steps.first?.bootsOut == true && removeLoaded.steps.first?.candidate != nil)

        // The ignore list refuses by plist path and by owner bundle id.
        try await h.ignore.add([IgnoreRule(addedFrom: .performance, target: .path(h.path("home/Library/LaunchAgents/com.a.agent.plist"))),
                                IgnoreRule(addedFrom: .applications, target: .bundleID("com.beta"))])
        let ignored = await h.engine.plan([try req("com.a.agent", .disable), try req("com.b.helper", .remove), try req("empty", .remove)])
        #expect(ignored.steps.map(\.item.label) == ["empty"])
        #expect(ignored.refused.allSatisfy { $0.refusal == .ignoredByUser } && ignored.refused.count == 2)
    }

    // MARK: Execute

    @Test func executeBootsOutTrashesUnregistersAndRestoresAfterATrashFailure() async throws {
        let h = try Harness()
        let plist = h.path("home/Library/LaunchAgents/com.a.agent.plist")
        h.disposal.failing.withLock { $0 = [plist] }   // the loaded agent's Trash step fails: its job must come back
        let scan = await h.engine.scan()
        let plan = await h.engine.plan([
            LoginItemRequest(item: try h.item(scan, "com.a.agent"), action: .remove),
            LoginItemRequest(item: try h.item(scan, "com.b.helper"), action: .remove),
            LoginItemRequest(item: try h.item(scan, "Beta"), action: .remove),
        ])
        #expect(plan.steps.count == 3 && plan.steps.first?.bootsOut == true)
        var events: [LoginItemsEvent] = []
        for await event in h.engine.execute(plan) { events.append(event) }
        guard case .started(let total)? = events.first, case .finished(let report)? = events.last else {
            Issue.record("stream shape \(events.count)")
            return
        }
        #expect(total == 3 && events.count == 5)
        let results = Dictionary(report.results.map { ($0.step.item.label, $0) }, uniquingKeysWith: { a, _ in a })
        let aResult = try #require(results["com.a.agent"])
        #expect(aResult.outcome == .failed && aResult.jobRestored && aResult.failure == .refused(.busy))
        #expect(aResult.toolResults.map(\.command) == [.launchctlBootout(domain: .gui(uid: 501), label: "com.a.agent"),
                                                      .launchctlBootstrap(domain: .gui(uid: 501), plistPath: plist)])
        let bResult = try #require(results["com.b.helper"])
        #expect(bResult.outcome == .done && bResult.disposal?.outcome == .trashed && bResult.toolResults.isEmpty)
        #expect(results["Beta"]?.outcome == .done)
        #expect(h.classic.removed.withLock { $0 } == [7])
        #expect(report.doneCount == 2 && report.notDoneCount == 1)
        #expect(h.tools.commands.withLock { $0 } == [.launchctlBootout(domain: .gui(uid: 501), label: "com.a.agent"),
                                                     .launchctlBootstrap(domain: .gui(uid: 501), plistPath: plist)])
        // The Trash plan handed to the disposal engine held exactly the remove steps' candidates.
        #expect(h.disposal.executed.withLock { $0.first?.items.map(\.candidate.name) } == ["com.a.agent.plist", "com.b.helper.plist"])
    }

    @Test func disableSkipsWhenLaunchdNoLongerRunsThisPlist() async throws {
        let h = try Harness()
        let scan = await h.engine.scan()
        let plan = await h.engine.plan([LoginItemRequest(item: try h.item(scan, "com.a.agent"), action: .disable)])
        h.tools.loaded.withLock { $0["com.a.agent"] = "/somewhere/else.plist" }
        var results: [LoginItemResult] = []
        for await event in h.engine.execute(plan) { if case .item(let r) = event { results.append(r) } }
        #expect(results.count == 1 && results[0].outcome == .skipped && results[0].toolResults.isEmpty)
        #expect(h.tools.commands.withLock { $0.isEmpty })

        // A remove goes on without the bootout when the plist is not what launchd runs.
        let removal = await h.engine.plan([LoginItemRequest(item: try h.item(scan, "com.a.agent"), action: .remove)])
        var removed: [LoginItemResult] = []
        for await event in h.engine.execute(removal) { if case .item(let r) = event { removed.append(r) } }
        #expect(removed.first?.outcome == .done && removed.first?.toolResults.isEmpty == true)
        #expect(h.disposal.executed.withLock { $0.count } == 1)
    }

    @Test func failedBootoutStopsTheRemoveBeforeTheTrash() async throws {
        let tools = PerfTools(running: ["com.a.agent"], failingBootouts: ["com.a.agent"])
        let h = try Harness(tools: tools)
        tools.loaded.withLock { $0["com.a.agent"] = h.path("home/Library/LaunchAgents/com.a.agent.plist") }
        let scan = await h.engine.scan()
        let plan = await h.engine.plan([LoginItemRequest(item: try h.item(scan, "com.a.agent"), action: .remove)])
        var results: [LoginItemResult] = []
        for await event in h.engine.execute(plan) { if case .item(let r) = event { results.append(r) } }
        #expect(results.count == 1 && results[0].outcome == .failed && !results[0].jobRestored)
        if case .error(.toolFailed(let command, let status, _))? = results[0].failure { #expect(command == "launchctl bootout" && status == 1) }
        else { Issue.record("failure \(String(describing: results[0].failure))") }
        #expect(h.disposal.executed.withLock { $0.isEmpty })
    }

    @Test func enableBootstrapsAndExpiredPlansFail() async throws {
        let h = try Harness()
        let scan = await h.engine.scan()
        let plan = await h.engine.plan([LoginItemRequest(item: try h.item(scan, "com.b.helper"), action: .enable)])
        #expect(plan.steps.first?.action == .enable)
        var results: [LoginItemResult] = []
        for await event in h.engine.execute(plan) { if case .item(let r) = event { results.append(r) } }
        #expect(results.first?.outcome == .done)
        #expect(h.tools.commands.withLock { $0 } == [.launchctlBootstrap(domain: .gui(uid: 501), plistPath: h.path("home/Library/LaunchAgents/com.b.helper.plist"))])

        let stale = LoginItemsPlan(runID: plan.runID, createdAt: Date(timeIntervalSinceNow: -3_600), steps: plan.steps, refused: [], disposal: nil)
        var staleResults: [LoginItemResult] = []
        for await event in h.engine.execute(stale) { if case .item(let r) = event { staleResults.append(r) } }
        #expect(staleResults.first?.outcome == .failed && staleResults.first?.failure == .refused(.planExpired))
    }

    // MARK: Maintenance

    @Test func maintenanceScanReportsPurgeableSnapshotsAndAdminRows() async throws {
        let tools = PerfTools(snapshots: ["2026-10-22-071500", "2026-10-21-093012"])
        let report = PurgeableSpaceReport(volumePath: "/", available: 1_000, availableImportant: 2_500)
        let scanner = MaintenanceScanner(tools: tools, purgeable: { _ in report })
        let scan = await scanner.scan()
        #expect(scan.tasks.map(\.id) == MaintenanceTaskID.allCases)
        let purgeable = try #require(scan.task(.purgeableSpace))
        #expect(purgeable.availability == .reportOnly && purgeable.purgeable?.purgeable == 1_500 && !purgeable.isRunnable)
        let snapshots = try #require(scan.task(.localSnapshots))
        #expect(snapshots.availability == .ready && snapshots.snapshots.map(\.id) == ["2026-10-21-093012", "2026-10-22-071500"])
        #expect(snapshots.snapshots.allSatisfy { $0.takenAt != nil && $0.name == "com.apple.TimeMachine.\($0.id).local" })
        #expect(scan.task(.flushDNSCache)?.availability == .needsAdministrator && scan.task(.reindexSpotlight)?.availability == .needsAdministrator)
        #expect(scan.runnableTasks.map(\.id) == [.localSnapshots])

        let none = await MaintenanceScanner(tools: PerfTools(), purgeable: { _ in nil }).scan()
        #expect(none.task(.localSnapshots)?.availability == .nothingToDo)
        #expect(none.task(.purgeableSpace)?.availability == .failed(.volumeUnavailable(name: "/")))
        let failing = await MaintenanceScanner(tools: PerfTools(listingFails: true), purgeable: { _ in report }).scan()
        if case .failed? = failing.task(.localSnapshots)?.availability {} else { Issue.record("listing failure not reported") }

        let live = try #require(MaintenanceScanner.readPurgeable(volumePath: "/"))
        #expect(live.availableImportant >= live.available && live.purgeable >= 0)
        let taken = try #require(LocalSnapshot.date(fromSnapshotDate: "2026-10-21-093012"))
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: taken)
        #expect(c.year == 2026 && c.month == 10 && c.day == 21 && c.hour == 9 && c.minute == 30 && c.second == 12)
        #expect(LocalSnapshot.date(fromSnapshotDate: "nope") == nil)
    }

    @Test func maintenancePlanRelistsAndExecuteRunsEachStep() async throws {
        let tools = PerfTools(snapshots: ["2026-10-21-093012"])
        let scanner = MaintenanceScanner(tools: tools, purgeable: { _ in nil })
        let plan = await scanner.plan(MaintenanceSelection(snapshotDates: ["2026-10-21-093012", "2020-01-01-000000", "2026-10-21-093012"]))
        #expect(plan.steps.map(\.id) == ["localSnapshots.2026-10-21-093012"] && plan.refused.map(\.item) == ["2020-01-01-000000"])
        #expect(plan.steps.first?.command == .tmutilDeleteLocalSnapshot(date: "2026-10-21-093012"))
        var events: [MaintenanceEvent] = []
        for await event in scanner.execute(plan) { events.append(event) }
        #expect(events.count == 3)
        if case .finished(let report)? = events.last {
            #expect(report.doneCount == 1 && report.notDoneCount == 0 && report.results.first?.tool?.exitStatus == 0)
        } else { Issue.record("no finished event") }
        #expect(tools.commands.withLock { $0 } == [.tmutilDeleteLocalSnapshot(date: "2026-10-21-093012")])

        let stale = MaintenancePlan(runID: plan.runID, createdAt: Date(timeIntervalSinceNow: -3_600), steps: plan.steps, refused: [])
        var staleResults: [MaintenanceStepResult] = []
        for await event in scanner.execute(stale) { if case .step(let r) = event { staleResults.append(r) } }
        #expect(staleResults.first?.outcome == .failed && staleResults.first?.note == "plan expired")
        #expect(tools.commands.withLock { $0.count } == 1)
    }

    // MARK: Parsers and state

    @Test func launchctlParsersReadServicesAndDisabledLists() {
        let printed = """
        gui/501 = {
        \ttype = login
        \tservices = {
        \t\t    7461   (pe) \tcom.apple.syncdefaultsd
        \t\t       0      0 \tcom.apple.DataDetectorsLocalSources
        \t\t       0      - \tcom.openai.atlas.update-helper
        \t\t   95089    -15 \tcom.bjango.istatmenus.agent
        \t\t       0    M   D   com.apple.xpc.loginitemregisterd
        \t}
        \tendpoints = {
        \t\t"com.apple.foo" = {
        \t\t}
        \t}
        }
        """
        let services = ToolOutputParser.launchdServices(fromPrint: printed)
        #expect(services.map(\.label) == ["com.apple.syncdefaultsd", "com.apple.DataDetectorsLocalSources", "com.openai.atlas.update-helper",
                                           "com.bjango.istatmenus.agent", "com.apple.xpc.loginitemregisterd"])
        #expect(services[0].pid == 7461 && services[0].lastExitStatus == nil)
        #expect(services[1].pid == nil && services[1].lastExitStatus == 0)
        #expect(services[3].pid == 95089 && services[3].lastExitStatus == -15)
        let disabledText = """

        \tdisabled services = {
        \t\t"com.bjango.istatmenus.agent" => enabled
        \t\t"com.apple.ManagedClientAgent.enrollagent" => disabled
        \t\t"com.openai.chat-helper" => enabled
        \t}
        """
        let switches = ToolOutputParser.launchdDisabled(fromPrintDisabled: disabledText)
        #expect(switches.disabled == ["com.apple.ManagedClientAgent.enrollagent"])
        #expect(switches.enabled == ["com.bjango.istatmenus.agent", "com.openai.chat-helper"])

        let state = LaunchdDomainState(services: Dictionary(services.map { ($0.label, $0) }, uniquingKeysWith: { a, _ in a }),
                                       disabled: switches.disabled, enabled: switches.enabled)
        #expect(state.state(of: "com.apple.syncdefaultsd") == .running)
        #expect(state.state(of: "com.openai.atlas.update-helper") == .loaded)
        #expect(state.state(of: "com.apple.ManagedClientAgent.enrollagent") == .disabled)
        #expect(state.state(of: "com.nobody") == .notLoaded)
        #expect(LaunchdDomainState.unreadable.state(of: "com.apple.syncdefaultsd") == .unknown)
    }

    @Test func classicServiceBindsOnThisMacAndRefusesRemovalInTests() {
        // Reading the classic list is harmless; removal is refused in a test process whatever the list holds.
        #expect(ClassicLoginItemsService.isAvailable)
        let service = ClassicLoginItemsService()
        #expect(service.list() != nil)
        if case .failure(let error) = service.remove(ClassicLoginItem(itemID: 0, name: "nothing", url: nil)) {
            #expect(error == .permissionDenied(path: "nothing", posixCode: EPERM))
        } else { Issue.record("removal ran in a test process") }
    }
}
