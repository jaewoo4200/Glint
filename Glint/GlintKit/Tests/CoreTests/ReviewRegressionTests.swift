// Regressions for the findings of the 2026-10-22 three-lens review of the Applications engine.
import Foundation
@testable import GlintCore
import Testing

/// A privileged route that fails every item (Finder refused, the user cancelled ...).
struct FailingPrivileged: PrivilegedRemoving {
    var route: PrivilegedRoute { .finderAppleEvent }
    func trash(_ items: [PrivilegedItem]) async -> [DisposalItemResult] {
        items.map { DisposalItemResult(id: $0.candidate.id, origin: $0.candidate.origin, path: $0.candidate.path, method: .moveToTrash,
                                       outcome: .failed, freedBytes: 0, failure: .error(.cancelled)) }
    }
}

@Suite struct ReviewRegressionTests {
    // MARK: Uninstaller

    struct Harness {
        let lib: LibraryFixture
        let ignore = InMemoryIgnoreStore()
        let processes: StubProcesses
        let tools: StubTools
        let uninstaller: Uninstaller
        let resources: [AppResource]

        init(running: Bool, quitOutcome: QuitOutcome = .quit, privileged: (any PrivilegedRemoving)? = nil,
             ignoreRules: [IgnoreRule] = []) async throws {
            lib = try LibraryFixture()
            let log = JSONLDeletionLog(directory: lib.fx.root.appending(path: "logs"))
            try await ignore.add(ignoreRules)
            let engine = DisposalEngine(policy: lib.policy, ignoreStore: ignore, log: log)
            let runningApps = running ? [RunningAppInfo(pid: 77, bundleID: "com.example.alpha", localizedName: "Alpha", bundleURL: lib.alpha.url)] : []
            processes = StubProcesses(running: runningApps, quitOutcome: quitOutcome)
            tools = StubTools(loaded: ["com.example.alpha.agent": lib.path("home/Library/LaunchAgents/com.example.alpha.agent.plist")])
            uninstaller = Uninstaller(policy: lib.policy, environment: lib.fx.environment(), disposal: engine, processes: processes,
                                      tools: tools, log: log, ignoreStore: ignore, privileged: privileged,
                                      settings: { DisposalSettings(alwaysTrash: false) }, quitTimeout: .milliseconds(10),
                                      regenerableDisposal: .removePermanently)
            let finder = lib.finder(ignore: IgnoreMatcher(rules: ignoreRules, loadedAt: Date()))
            let index = try await finder.buildIndex()
            resources = await finder.resources(for: lib.alpha, in: index, catalog: [lib.alpha, lib.beta],
                                               ignore: IgnoreMatcher(rules: ignoreRules, loadedAt: Date()))
        }

        var regenerable: [AppResource] { resources.filter { $0.kind != .bundle && $0.kind.isRegenerable && $0.isPreselected(mode: .uninstall) } }
        func agent() throws -> AppResource {
            try #require(resources.first { $0.kind == .launchAgent && $0.evidence.first?.rule == .launchdProgramInsideBundle })
        }
        func run(_ plan: UninstallPlan) async -> (report: UninstallReport?, skipped: [SkippedApp]) {
            var skipped: [SkippedApp] = []
            var report: UninstallReport?
            for await event in uninstaller.execute(plan) {
                if case .appSkipped(let s) = event { skipped.append(s) }
                if case .finished(let r) = event { report = r }
            }
            return (report, skipped)
        }
        /// A privileged item for the bundle, as makePlan would build one for a root-owned app.
        func privilegedBundle() throws -> PrivilegedItem {
            let root = try lib.policy.makeRoot(.appFolder(.userApplications)).get()
            let candidate = try #require(uninstaller.privilegedCandidate(resources[0], root: root, origin: .application(bundleID: "com.example.alpha", kind: .bundle)))
            return PrivilegedItem(appID: lib.alpha.id, candidate: candidate, kind: .appBundle)
        }
    }

    @Test func aFailedPrivilegedStepRestoresTheBootedOutJobs() async throws {
        let h = try await Harness(running: false, privileged: FailingPrivileged())
        let agent = try h.agent()
        var plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.regenerable + [agent])], mode: .uninstall)
        plan.privileged = [try h.privilegedBundle()]
        let (report, skipped) = await h.run(plan)
        #expect(skipped.map(\.reason) == [UninstallToken.privilegedFailed])
        let commands = h.tools.commands.withLock { $0 }
        try #require(commands.count == 2)
        if case .launchctlBootout = commands[0] {} else { Issue.record("no bootout") }
        if case .launchctlBootstrap(_, let path) = commands[1] { #expect(path == agent.id) } else { Issue.record("no bootstrap after the privileged failure") }
        #expect(report?.disposal.results.isEmpty == true && h.lib.fx.exists("home/Library/Caches/com.example.alpha"))
    }

    @Test func noPrivilegedRouteLeavesJobsAndProcessesUntouched() async throws {
        let h = try await Harness(running: false, privileged: nil)
        let agent = try h.agent()
        var plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.regenerable + [agent])], mode: .uninstall)
        plan.privileged = [try h.privilegedBundle()]
        let (_, skipped) = await h.run(plan)
        #expect(skipped.map(\.reason) == [UninstallToken.privilegedUnavailable])
        let commands = h.tools.commands.withLock { $0 }
        #expect(commands.isEmpty)
        #expect(h.lib.fx.exists("home/Library/Caches/com.example.alpha"))
    }

    @Test func anIgnoredAppIsRefusedWhole() async throws {
        let rule = IgnoreRule(addedFrom: .applications, target: .bundleID("com.example.alpha"))
        let h = try await Harness(running: false, ignoreRules: [rule])
        #expect(h.resources.first?.kind == .bundle && h.resources.first?.refusal == .ignoredByUser)
        let plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.resources)], mode: .uninstall)
        #expect(plan.userDisposal.items.isEmpty && plan.privileged.isEmpty && plan.bootouts.isEmpty)
        #expect(!plan.userDisposal.refused.isEmpty && plan.userDisposal.refused.allSatisfy { $0.refusal == .ignoredByUser })
    }

    @Test func candidatesCarryTheOwnerHintAndALateStarterIsQuit() async throws {
        let h = try await Harness(running: false)
        let plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.regenerable)], mode: .uninstall)
        #expect(plan.toQuit.isEmpty)
        let hint = try #require(plan.userDisposal.items.first?.candidate.ownerHint)
        #expect(hint.bundleIDs.contains("com.example.alpha") && hint.bundleIDs.contains("com.example.alpha.helper") && hint.appNames == ["Alpha"])
        // Alpha starts after the sheet was built: execute still quits it (and its helpers) before touching anything.
        h.processes.state.withLock { $0.running = [RunningAppInfo(pid: 78, bundleID: "com.example.alpha", localizedName: "Alpha", bundleURL: h.lib.alpha.url)] }
        let (report, skipped) = await h.run(plan)
        #expect(h.processes.state.withLock { $0.quitRequests } == [h.lib.alpha.url] && skipped.isEmpty)
        #expect(report?.completedApps == [h.lib.alpha.id])
    }

    // MARK: Leftovers and matching

    @Test func groupContainersOfInstalledAppsAndAppleAreNotLeftovers() async throws {
        let lib = try LibraryFixture()
        let fx = lib.fx
        try fx.file("home/Library/Group Containers/group.ai.perplexity.mac/x", bytes: 10)
        try fx.file("home/Library/Group Containers/group.ai.perplexity.app/x", bytes: 10)
        try fx.file("home/Library/Group Containers/group.com.0804team.keyclu/x", bytes: 10)
        try fx.file("home/Library/Group Containers/243LU875E5.groups.com.apple.podcasts/x", bytes: 10)
        try fx.file("home/Library/Group Containers/QWERT12345.group.com.gone.retired/x", bytes: 10)
        try fx.file("home/Library/Preferences/systemgroup.com.apple.icloud.searchpartyd.sharedsettings.plist", bytes: 10)
        let perplexity = ResourceMatchingTests.app(fx.root.appending(path: "home/Applications/Perplexity.app").path(percentEncoded: false),
                                                   id: "ai.perplexity.mac", name: "Perplexity", team: "PERPLX1234",
                                                   groups: ["group.ai.perplexity.mac", "group.ai.perplexity.app"])
        let keyclu = ResourceMatchingTests.app(fx.root.appending(path: "home/Applications/KeyClu.app").path(percentEncoded: false),
                                               id: "com.0804team.keyclu", name: "KeyClu")
        let finder = lib.finder()
        let index = try await finder.buildIndex()
        let groups = await finder.leftovers(in: index, catalog: [lib.alpha, perplexity, keyclu], ignore: .empty())
        #expect(groups.map(\.id) == ["com.gone.retired"])
        #expect(groups[0].displayName == "retired" && groups[0].resources.first?.kind == .groupContainer)
        #expect(ResourceMatching.isProtectedNamespace("243LU875E5.groups.com.apple.podcasts"))
        #expect(ResourceMatching.isProtectedNamespace("systemgroup.com.apple.icloud.searchpartyd.sharedsettings"))
        #expect(ResourceMatching.bareGroupID("ABCDE12345.group.com.example.shared") == "com.example.shared")
        #expect(ResourceMatching.bareGroupID("group.ai.perplexity.mac") == "ai.perplexity.mac")
        #expect(ResourceMatching.bareGroupID("com.example.plain") == "com.example.plain")
    }

    @Test func vendorHelpersAndPackagedSoftwareAreNotLeftovers() async throws {
        let lib = try LibraryFixture()
        let fx = lib.fx
        try fx.file("home/Library/Preferences/jetbrains.py.261.plist", bytes: 10)               // PyCharm's own prefs
        try fx.file("home/Library/Containers/io.macfuse.app.fsmodule.x/Data/x", bytes: 10)     // macFUSE, installed by a package
        try fx.file("home/Library/Group Containers/com.dropbox.client.crashpad/x", bytes: 10) // Dropbox updater, an embedded helper
        try fx.file("home/Library/Application Support/com.gone.studio/x", bytes: 10)          // a real orphan
        let pycharm = ResourceMatchingTests.app(fx.root.appending(path: "home/Applications/PyCharm.app").path(percentEncoded: false),
                                                id: "com.jetbrains.pycharm", name: "PyCharm")
        let dropbox = ResourceMatchingTests.app(fx.root.appending(path: "home/Applications/Dropbox.app").path(percentEncoded: false),
                                                id: "com.getdropbox.dropbox", name: "Dropbox", embedded: ["com.dropbox.DropboxUpdater"])
        let finder = lib.finder()
        var index = try await finder.buildIndex()
        index.receipts = PkgReceiptIndex(receiptsDirModified: Date(), receipts: [
            PkgReceipt(id: "io.macfuse.installer.components.core", volume: "/", location: "", sampleLeafPaths: [], isLive: true),
        ])
        let groups = await finder.leftovers(in: index, catalog: [lib.alpha, pycharm, dropbox], ignore: .empty())
        #expect(groups.map(\.id) == ["com.gone.studio"] && groups[0].strength == .strong)
        #expect(ResourceMatching.vendorWord(of: "jetbrains.py.261") == "jetbrains" && ResourceMatching.vendorWord(of: "com.jetbrains.pycharm") == "jetbrains")
        #expect(ResourceMatching.vendorWord(of: "com.apple.finder") == nil)
    }

    @Test func appleSignedNonSystemAppsGetNoVendorPrefixChannel() async throws {
        let lib = try LibraryFixture()
        let fx = lib.fx
        try fx.file("home/Library/Preferences/com.apple.finder.plist", bytes: 10)
        try fx.file("home/Library/Caches/com.apple.finder/x", bytes: 10)
        try fx.file("home/Library/Caches/com.apple.dt.xcode/x", bytes: 10)
        var xcode = ResourceMatchingTests.app(fx.root.appending(path: "home/Applications/Xcode.app").path(percentEncoded: false),
                                              id: "com.apple.dt.xcode", name: "Xcode", vendor: "Apple")
        xcode.removability = .needsAdmin
        let finder = lib.finder()
        let index = try await finder.buildIndex()
        let resources = await finder.resources(for: xcode, in: index, catalog: [xcode, lib.alpha], ignore: .empty())
        #expect(!resources.contains { $0.evidence.first?.rule == .vendorPrefix })
        #expect(resources.contains { $0.id.hasSuffix("/com.apple.dt.xcode") && $0.evidence.first?.rule == .exactBundleID })
        #expect(!resources.contains { $0.id.hasSuffix("com.apple.finder.plist") })
    }
}
