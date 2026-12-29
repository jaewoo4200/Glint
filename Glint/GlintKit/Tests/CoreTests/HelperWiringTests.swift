import Foundation
@testable import GlintCore
import Synchronization
import Testing

/// A helper that records every request; `checks` runs the app-side HelperRules preflight first, as HelperClient does.
final class StubHelper: PrivilegedRunning, Sendable {
    let enabled: Bool
    let checks: Bool
    let reply: HelperItemResult.Outcome
    let requests = Mutex<[HelperRequest]>([])

    init(enabled: Bool = true, checks: Bool = true, reply: HelperItemResult.Outcome = .done) {
        self.enabled = enabled
        self.checks = checks
        self.reply = reply
    }

    func status() async -> HelperStatus { enabled ? .enabled : .notRegistered }
    func register() async -> HelperStatus { .requiresApproval }
    func unregister() async -> HelperStatus { .notRegistered }
    func openApprovalSettings() async {}

    func perform(_ request: HelperRequest) async -> HelperReply.Outcome {
        requests.withLock { $0.append(request) }
        if checks, let refusal = HelperClient.preflight(request) { return .refused(reason: refusal.reason) }
        guard case .trash(let items, _, let trash) = request else { return .ok }
        let reason: String? = reply == .refused ? "changed since scan" : nil
        return .items(items.map {
            HelperItemResult(path: $0.path, outcome: reply, trashedPath: reply == .done ? trash + "/" + ($0.path as NSString).lastPathComponent : nil,
                             reason: reason)
        })
    }
}

extension PerformanceEngineTests {
    static let daemonPlist = "/Library/LaunchDaemons/com.vendor.daemon.plist"
    static let agentPlist = "/Library/LaunchAgents/com.vendor.agent.plist"

    static func systemItem(_ label: String, kind: LoginItemKind, plist: String, viaHelper: Bool = true) -> LoginItem {
        LoginItem(id: plist, kind: kind, label: label, name: label, plistURL: URL(filePath: plist), program: "/opt/vendor/bin/tool",
                  domain: kind == .localLaunchDaemon ? .system : .gui(uid: 501), state: .running, loadedFrom: plist,
                  protection: LoginItemRules.protection(label: label, program: "/opt/vendor/bin/tool"), viaHelper: viaHelper)
    }

    func systemEngine(_ h: Harness, helper: StubHelper) -> LoginItemsEngine {
        LoginItemsEngine(environment: h.fx.environment(), policy: h.policy, tools: h.tools, disposal: h.disposal, ignoreStore: h.ignore,
                         privileged: helper, helperTrashPath: "/Users/tester/.Trash", plistInode: { _ in 42 }, uid: 501)
    }

    @Test func systemScopePlansHelperRequestsAndRefusesWhatTheHelperWould() async throws {
        let h = try Harness()
        let helper = StubHelper()
        let engine = systemEngine(h, helper: helper)
        let daemon = Self.systemItem("com.vendor.daemon", kind: .localLaunchDaemon, plist: Self.daemonPlist)
        let agent = Self.systemItem("com.vendor.agent", kind: .localLaunchAgent, plist: Self.agentPlist)
        #expect(daemon.availableActions == [.disable, .remove] && agent.availableActions == [.disable, .remove])

        let trashDaemon = HelperRequest.trash(items: [HelperPath(path: Self.daemonPlist, kind: .launchdPlist, inode: 42)], ownerUID: 501,
                                              trashPath: "/Users/tester/.Trash")
        let removes = await engine.plan([LoginItemRequest(item: daemon, action: .remove), LoginItemRequest(item: agent, action: .remove)])
        #expect(removes.refused.isEmpty && removes.steps.count == 2 && removes.steps.allSatisfy(\.movesPlistToTrash))
        #expect(removes.steps[0].helperRequests == [.launchd(action: .bootout, label: "com.vendor.daemon", plistPath: Self.daemonPlist), trashDaemon])
        #expect(removes.steps[1].bootsOut && removes.steps[1].helperRequests.count == 1)
        if case .trash(let items, _, _)? = removes.steps[1].helperTrash { #expect(items.map(\.path) == [Self.agentPlist]) }
        else { Issue.record("no trash request for the agent") }

        let disable = await engine.plan([LoginItemRequest(item: daemon, action: .disable), LoginItemRequest(item: agent, action: .disable)])
        #expect(disable.steps.map(\.helperRequests) == [[.launchd(action: .bootout, label: "com.vendor.daemon", plistPath: Self.daemonPlist)], []])

        // Protected by HelperRules only (not on the app's dot-boundary deny list): refused at plan, never at the daemon.
        let lookalike = Self.systemItem("com.jaewoolee.GlintX", kind: .localLaunchDaemon, plist: "/Library/LaunchDaemons/com.jaewoolee.GlintX.plist")
        #expect(lookalike.protection == nil)
        let refused = await engine.plan([LoginItemRequest(item: lookalike, action: .disable)])
        #expect(refused.steps.isEmpty && refused.refused.first?.refusal == .denylisted("com.jaewoolee.GlintX"))

        // Without the helper the rows stay shown only.
        let shownOnly = Self.systemItem("com.vendor.daemon", kind: .localLaunchDaemon, plist: Self.daemonPlist, viaHelper: false)
        #expect(shownOnly.availableActions.isEmpty)
        let off = await systemEngine(h, helper: StubHelper(enabled: false)).plan([LoginItemRequest(item: daemon, action: .remove)])
        #expect(off.steps.isEmpty && off.refused.first?.refusal == .privilegedTargetNotAllowed)
        #expect(helper.requests.withLock { $0.isEmpty })
    }

    /// Every label HelperRules protects is protected by LoginItemRules too, so the review never offers a row the daemon refuses.
    @Test func helperProtectionAgreesWithTheDenyList() {
        for prefix in HelperRules.protectedLabelPrefixes {
            let label = (prefix.hasSuffix(".") ? String(prefix.dropLast()) : prefix) + ".x.daemon"
            let plist = "/Library/LaunchDaemons/\(label).plist"
            #expect(LoginItemRules.protection(label: label) != nil, "\(label) not on the deny list")
            #expect(HelperRules.checkLaunchd(action: .bootout, label: label, plistPath: plist) != nil, "\(label) not refused by the helper")
        }
        #expect(LoginItemRules.protection(label: "com.vendor.daemon") == nil)
        #expect(HelperRules.checkLaunchd(action: .bootout, label: "com.vendor.daemon", plistPath: Self.daemonPlist) == nil)
    }

    @Test func systemScopeRunBootsOutThroughTheRightDomainAndTrashesThroughTheHelper() async throws {
        let tools = PerfTools(loaded: ["com.vendor.daemon": Self.daemonPlist, "com.vendor.agent": Self.agentPlist])
        let h = try Harness(tools: tools)
        let helper = StubHelper()
        let engine = systemEngine(h, helper: helper)
        let daemon = Self.systemItem("com.vendor.daemon", kind: .localLaunchDaemon, plist: Self.daemonPlist)
        let agent = Self.systemItem("com.vendor.agent", kind: .localLaunchAgent, plist: Self.agentPlist)
        let plan = await engine.plan([LoginItemRequest(item: daemon, action: .remove), LoginItemRequest(item: agent, action: .remove)])
        var report: LoginItemsReport?
        for await event in engine.execute(plan) { if case .finished(let r) = event { report = r } }
        let results = try #require(report).results
        #expect(results.map(\.outcome) == [.done, .done])
        #expect(results.allSatisfy { $0.disposal?.outcome == .trashed && $0.disposal?.trashedPath?.hasPrefix("/Users/tester/.Trash/") == true })
        let sent = helper.requests.withLock { $0 }
        #expect(sent.count == 3)
        #expect(sent.first == .launchd(action: .bootout, label: "com.vendor.daemon", plistPath: Self.daemonPlist))
        // The agent lives in the user's session: the app boots it out itself.
        #expect(tools.commands.withLock { $0 } == [.launchctlBootout(domain: .gui(uid: 501), label: "com.vendor.agent")])
    }

    @Test func aRefusedHelperTrashPutsTheDaemonBack() async throws {
        let h = try Harness(tools: PerfTools(loaded: ["com.vendor.daemon": Self.daemonPlist]))
        let helper = StubHelper(reply: .refused)
        let engine = systemEngine(h, helper: helper)
        let plan = await engine.plan([LoginItemRequest(item: Self.systemItem("com.vendor.daemon", kind: .localLaunchDaemon, plist: Self.daemonPlist),
                                                       action: .remove)])
        var report: LoginItemsReport?
        for await event in engine.execute(plan) { if case .finished(let r) = event { report = r } }
        let result = try #require(report?.results.first)
        #expect(result.outcome == .failed && result.jobRestored && result.failure == .refused(.changed("inode")))
        #expect(helper.requests.withLock { $0.last } == .launchd(action: .bootstrap, label: "com.vendor.daemon", plistPath: Self.daemonPlist))
    }
}

extension UninstallerTests {
    @Test func helperRouteTrashesRootOwnedItemsWithOneTypedRequest() async throws {
        let h = try await Harness(running: false)
        let helper = StubHelper(checks: false)
        let remover = HelperRemover(privileged: helper, home: "/Users/tester", uid: 501)
        let uninstaller = Uninstaller(policy: h.lib.policy, environment: h.lib.fx.environment(),
                                      disposal: DisposalEngine(policy: h.lib.policy, ignoreStore: h.ignore, log: h.log),
                                      processes: h.processes, tools: h.tools, log: h.log, ignoreStore: h.ignore, privileged: remover,
                                      settings: { DisposalSettings(alwaysTrash: false) }, quitTimeout: .milliseconds(10),
                                      regenerableDisposal: .removePermanently)
        var plan = await uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.regenerable)], mode: .uninstall)
        let root = try h.lib.policy.makeRoot(.appFolder(.userApplications)).get()
        let candidate = try #require(uninstaller.privilegedCandidate(h.resources[0], root: root,
                                                                       origin: .application(bundleID: "com.example.alpha", kind: .bundle)))
        plan.privileged = [PrivilegedItem(appID: h.lib.alpha.id, candidate: candidate, kind: .appBundle)]
        var report: UninstallReport?
        var skipped: [SkippedApp] = []
        for await event in uninstaller.execute(plan) {
            if case .appSkipped(let s) = event { skipped.append(s) }
            if case .finished(let r) = event { report = r }
        }
        #expect(skipped.isEmpty && report?.completedApps == [h.lib.alpha.id])
        #expect(report?.privilegedResults.map(\.outcome) == [.trashed])
        let expected = HelperRequest.trash(items: [HelperPath(path: candidate.path, kind: .appBundle, inode: candidate.fingerprint.inode)],
                                           ownerUID: 501, trashPath: "/Users/tester/.Trash")
        #expect(helper.requests.withLock { $0 } == [expected])
    }

    @Test func helperRefusalsMapToRefusalsAndTheRouterFollowsTheHelper() async throws {
        let h = try await Harness(running: false)
        let root = try h.lib.policy.makeRoot(.appFolder(.userApplications)).get()
        let candidate = try #require(h.uninstaller.privilegedCandidate(h.resources[0], root: root,
                                                                         origin: .application(bundleID: "com.example.alpha", kind: .bundle)))
        let item = PrivilegedItem(appID: h.lib.alpha.id, candidate: candidate, kind: .appBundle)
        let refused = await HelperRemover(privileged: StubHelper(checks: false, reply: .refused), home: "/Users/tester").trash([item])
        #expect(refused.map(\.outcome) == [.failed] && refused.first?.failure == .refused(.changed("inode")))
        let off = await HelperRemover(privileged: StubHelper(enabled: true, checks: true), home: "/Users/tester").trash([item])
        #expect(off.first?.failure == .refused(.privilegedTargetNotAllowed))   // a fixture path is not in /Applications

        let enabled = StubHelper(checks: false)
        let router = PrivilegedRouter(privileged: enabled, helper: HelperRemover(privileged: enabled, home: "/Users/tester"),
                                      fallback: FailingPrivileged(), isHelperEnabled: { true })
        #expect(router.route == .helper)
        #expect(await router.trash([item]).map(\.outcome) == [.trashed] && enabled.requests.withLock { $0.count } == 1)

        let disabled = StubHelper(enabled: false, checks: false)
        let fallback = PrivilegedRouter(privileged: disabled, helper: HelperRemover(privileged: disabled, home: "/Users/tester"),
                                        fallback: FailingPrivileged(), isHelperEnabled: { false })
        #expect(fallback.route == .finderAppleEvent)
        #expect(await fallback.trash([item]).map(\.outcome) == [.failed] && disabled.requests.withLock { $0.isEmpty })
    }
}

struct HelperBundleTests {
    /// The daemon's plist and program sit beside Contents/Resources (SMAppService.daemon's layout), where a Bundle
    /// resource lookup never finds them; the real build read "사용할 수 없음" that way (2026-11-03). The check reads
    /// the two paths directly, and a plist that is in Resources does not count.
    @Test func helperIsFoundBesideResourcesNotInThem() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appending(path: "glint-helper-bundle-\(UUID().uuidString)")
        let app = base.appending(path: "Glint.app")
        defer { try? fm.removeItem(at: base) }
        #expect(!HelperClient.bundleHasHelper(app))
        try fm.createDirectory(at: app.appending(path: "Contents/Resources/Library/LaunchDaemons"), withIntermediateDirectories: true)
        try Data().write(to: app.appending(path: "Contents/Resources/Library/LaunchDaemons/\(GlintHelper.plistName)"))
        #expect(!HelperClient.bundleHasHelper(app))
        try fm.createDirectory(at: app.appending(path: "Contents/Library/LaunchDaemons"), withIntermediateDirectories: true)
        try Data().write(to: app.appending(path: "Contents/Library/LaunchDaemons/\(GlintHelper.plistName)"))
        #expect(!HelperClient.bundleHasHelper(app))
        try fm.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try Data().write(to: app.appending(path: "Contents/MacOS/GlintHelper"))
        #expect(HelperClient.bundleHasHelper(app))
    }
}
