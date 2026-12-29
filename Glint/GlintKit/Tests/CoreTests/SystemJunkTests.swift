import Darwin
import Foundation
import GlintCore
import Testing

/// A helper that answers from a script, records what it was asked, and never touches a file.
actor ScriptedHelper: PrivilegedRunning {
    var enabled: Bool
    var requests: [HelperRequest] = []
    var statusCalls = 0
    var answer: (HelperRequest) -> HelperReply.Outcome

    init(enabled: Bool, answer: @escaping (HelperRequest) -> HelperReply.Outcome = { _ in .ok }) {
        self.enabled = enabled
        self.answer = answer
    }

    func status() async -> HelperStatus {
        statusCalls += 1
        return enabled ? .enabled : .notRegistered
    }
    func register() async -> HelperStatus { .requiresApproval }
    func unregister() async -> HelperStatus { .notRegistered }
    func openApprovalSettings() async {}
    func perform(_ request: HelperRequest) async -> HelperReply.Outcome {
        requests.append(request)
        return answer(request)
    }
}

@Suite struct SystemJunkTests {
    struct Harness {
        let fx: Fixture
        let env: EngineEnvironment
        let policy: SafetyPolicy
        let catalog: [JunkCategoryDefinition]

        init() throws {
            fx = try Fixture()
            try fx.dir("home")
            try fx.file("system/Library/Caches/com.vendor.cache/a.bin", bytes: 40_000, fill: 1)
            try fx.file("system/Library/Caches/com.apple.something/b.bin", bytes: 20_000, fill: 2)
            try fx.file("system/Library/Caches/com.apple.iconservices.store/c.bin", bytes: 20_000, fill: 3)
            try fx.file("system/Library/Logs/Vendor/one.log", bytes: 30_000, fill: 4)
            try fx.file("system/Library/Logs/DiagnosticReports/x.ips", bytes: 30_000, fill: 5)
            try fx.file("system/private/var/log/asl/2026.10.01.G80.asl", bytes: 30_000, fill: 6)
            env = fx.environment()
            catalog = GlintJunkCatalog.systemCategories
            policy = SafetyPolicy(environment: env, catalog: RootCatalog(junkRoots: catalog.rootCatalog))
        }

        func scan() async -> [JunkCategoryResult] {
            let scanner = JunkScanner(catalog: catalog, policy: policy)
            var results: [JunkCategoryResult] = []
            for await event in scanner.scan(JunkScanRequest(categories: catalog.map(\.id), ignore: .empty(), fullDiskAccess: .unknown)) {
                if case .categoryFinished(let r) = event { results.append(r) }
            }
            return results
        }
    }

    @Test func fixtureSystemRootResolvesAbsoluteCatalogPaths() throws {
        let h = try Harness()
        #expect(h.env.expand("/Library/Caches") == h.fx.canonicalRoot + "/system/Library/Caches")
        #expect(h.env.expand("/var/log/asl") == h.fx.canonicalRoot + "/system/private/var/log/asl")
        #expect(h.env.expand("~/Library") == h.env.homePath + "/Library")
        #expect(h.env.systemPath(h.fx.canonicalRoot + "/system/Library/Caches/x") == "/Library/Caches/x")
        #expect(h.env.systemPath("/Users/me/x") == "/Users/me/x")
    }

    @Test func systemCategoriesScanAsHelperBackedCandidates() async throws {
        let h = try Harness()
        let results = await h.scan()
        let caches = try #require(results.first { $0.id == "systemCaches" })
        let logs = try #require(results.first { $0.id == "systemLogs" })
        #expect(Set(caches.items.map(\.candidate.name)) == ["com.vendor.cache", "com.apple.something"])
        #expect(caches.items.allSatisfy { $0.candidate.needsAdmin && $0.candidate.helperKind == .systemCacheEntry && !$0.isSmartSelected })
        #expect(caches.items.first { $0.candidate.name == "com.apple.something" }?.uncheckedReason != nil)
        #expect(Set(logs.items.map(\.candidate.name)) == ["Vendor", "2026.10.01.G80.asl"])
        #expect(logs.items.allSatisfy { $0.candidate.helperKind == .systemLogEntry })
        #expect(caches.items.first { $0.candidate.name == "com.vendor.cache" }?.candidate.allocatedBytes ?? 0 >= 40_000)
    }

    @Test func helperItemsWaitForTheHelperAndThenGoThroughIt() async throws {
        let h = try Harness()
        let results = await h.scan()
        let candidates = results.flatMap(\.items).map(\.candidate)
        let log = JSONLDeletionLog(directory: h.fx.root.appending(path: "logs"))

        let disabled = DisposalEngine(policy: h.policy, ignoreStore: InMemoryIgnoreStore(), log: log,
                                      privileged: ScriptedHelper(enabled: false))
        let waiting = await disabled.plan(candidates, module: .cleanup, settings: DisposalSettings())
        #expect(waiting.items.isEmpty && waiting.needsAdmin.count == candidates.count)

        let helper = ScriptedHelper(enabled: true) { request in
            guard case .remove(let items) = request else { return .refused(reason: "unexpected") }
            return .items(items.map { item in
                item.path.hasSuffix("com.apple.something")
                    ? HelperItemResult(path: item.path, outcome: .refused, reason: "protected")
                    : HelperItemResult(path: item.path, outcome: .done, freedBytes: 12_345)
            })
        }
        let engine = DisposalEngine(policy: h.policy, ignoreStore: InMemoryIgnoreStore(), log: log, privileged: helper)
        let plan = await engine.plan(candidates, module: .cleanup, settings: DisposalSettings(alwaysTrash: true))
        #expect(plan.needsAdmin.isEmpty && plan.items.count == candidates.count)
        #expect(plan.items.allSatisfy { if case .helper = $0.route { true } else { false } })
        #expect(plan.items.allSatisfy { $0.method == .removePermanently })

        var items: [DisposalItemResult] = []
        var report: DisposalReport?
        for await event in engine.execute(plan) {
            switch event {
            case .item(let r): items.append(r)
            case .finished(let r): report = r
            default: break
            }
        }
        let requests = await helper.requests
        #expect(requests.count == 1)
        guard case .remove(let sent)? = requests.first else { Issue.record("no remove request"); return }
        #expect(Set(sent.map(\.path)) == ["/Library/Caches/com.vendor.cache", "/Library/Caches/com.apple.something",
                                           "/Library/Logs/Vendor", "/private/var/log/asl/2026.10.01.G80.asl"])
        #expect(sent.allSatisfy { HelperRules.check($0) == nil })
        #expect(items.count == candidates.count)
        #expect(items.filter { $0.outcome == .removed }.count == 3)
        #expect(items.first { $0.path.hasSuffix("com.apple.something") }?.outcome == .failed)
        let freed: ByteCount = try #require(report).freedBytes
        #expect(freed == ByteCount(37_035))
        let records = await log.recent(days: 1)
        #expect(records.filter { $0.phase == .intent }.count == 4 && records.filter { $0.phase == .result }.count == 4)
        #expect(h.fx.exists("system/Library/Caches/com.vendor.cache/a.bin"))   // the scripted helper touched nothing
    }

    @Test func aHelperFailureFailsEveryItemWithoutGuessing() async throws {
        let h = try Harness()
        let candidates = await h.scan().flatMap(\.items).map(\.candidate)
        let log = JSONLDeletionLog(directory: h.fx.root.appending(path: "logs"))
        let helper = ScriptedHelper(enabled: true) { _ in .failed(reason: "no reply from the helper", exitStatus: nil) }
        let engine = DisposalEngine(policy: h.policy, ignoreStore: InMemoryIgnoreStore(), log: log, privileged: helper)
        let plan = await engine.plan(candidates, module: .cleanup, settings: DisposalSettings())
        var items: [DisposalItemResult] = []
        for await event in engine.execute(plan) { if case .item(let r) = event { items.append(r) } }
        #expect(items.count == candidates.count && items.allSatisfy { $0.outcome == .failed && $0.freedBytes == 0 })
    }
}
