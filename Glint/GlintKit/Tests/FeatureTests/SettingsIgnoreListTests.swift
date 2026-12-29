import Foundation
import GlintCore
@testable import GlintFakes
@testable import GlintFeatures
import Testing

/// Settings › 무시 목록 over the fake ignore store: load, add, remove, per-module clear, fail closed, reset.
@Suite("Settings ignore list") struct SettingsIgnoreListTests {
    @Test("load shows the sample rules, newest first, with missing targets and per-module counts")
    func load() async {
        let world = FakeWorld()
        let store = GlintFeatures.IgnoreListStore(services: .fake(world: world))
        await store.load()
        #expect(store.unavailable == nil)
        #expect(store.rules.count == world.sample.ignoreRules.count)
        #expect(store.visibleRules.map(\.addedAt) == store.visibleRules.map(\.addedAt).sorted(by: >))
        #expect(store.missing.isSubset(of: Set(store.rules.map(\.id))))
        #expect(store.modulesWithRules == Module.allCases.filter { m in store.rules.contains { $0.addedFrom == m } })
        #expect(store.modulesWithRules.reduce(0) { $0 + store.count(from: $1) } == store.rules.count)

        store.filterModule = .spaceMap
        #expect(!store.visibleRules.isEmpty && store.visibleRules.allSatisfy { $0.addedFrom == .spaceMap })
        #expect(store.visibleRules == store.rules(from: .spaceMap))
    }

    @Test("add (deduped on target), remove selected, remove everything from one module")
    func addAndRemove() async {
        let world = FakeWorld()
        let store = GlintFeatures.IgnoreListStore(services: .fake(world: world))
        await store.load()
        let start = store.rules.count

        await store.add(.bundleID("com.example.tool"), from: .cleanup, note: "테스트")
        #expect(store.rules.count == start + 1 && store.actionError == nil)
        await store.add(.bundleID("com.example.tool"), from: .cleanup)
        #expect(store.rules.count == start + 1)
        let added = store.rules.first { $0.target == .bundleID("com.example.tool") }!
        #expect(store.title(added) == "com.example.tool" && store.kindText(added) == "앱" && added.note == "테스트")

        await store.remove([added.id])
        #expect(store.rules.count == start && !store.rules.contains { $0.id == added.id })

        let lensCount = store.count(from: .spaceMap)
        #expect(lensCount > 0)
        store.filterModule = .spaceMap
        await store.removeAll(from: .spaceMap)
        #expect(store.count(from: .spaceMap) == 0 && store.rules.count == start - lensCount)
        #expect(store.filterModule == nil)   // the filter falls back once its module has no rules
        #expect(world.ignoreRules.count == store.rules.count)
    }

    @Test("an unreadable list fails closed; reset starts over with an empty list")
    func failClosedAndReset() async {
        let world = FakeWorld(failures: .ignoreListUnavailable)
        let store = GlintFeatures.IgnoreListStore(services: .fake(world: world))
        await store.load()
        guard case .ignoreListUnavailable = store.unavailable else {
            Issue.record("expected the fail-closed state, got \(String(describing: store.unavailable))")
            return
        }
        #expect(store.rules.isEmpty)

        await store.remove([world.sample.ignoreRules[0].id])
        #expect(store.actionError != nil)   // every change refuses while unavailable

        await store.reset()
        #expect(store.unavailable == nil && store.actionError == nil)
        #expect(store.rules.isEmpty && world.ignoreRules.isEmpty)

        await store.add(.path(world.sample.path("~/Movies")), from: .spaceMap)
        #expect(store.rules.count == 1)
    }

    @Test("rule titles and kinds read in Korean")
    func presentation() async {
        let store = GlintFeatures.IgnoreListStore(services: .fake())
        let path = IgnoreRule(addedFrom: .cleanup, target: .path("/Users/u/Library/Caches/com.figma.Desktop"))
        #expect(store.title(path) == "com.figma.Desktop" && store.describe(path) == "/Users/u/Library/Caches/com.figma.Desktop")
        let pattern = IgnoreRule(addedFrom: .spaceMap, target: .namePattern(.suffix(".sketch")))
        #expect(store.title(pattern) == "이름 끝: .sketch" && store.kindText(pattern) == "이름 규칙 · 모든 위치")
        let category = IgnoreRule(addedFrom: .cleanup, target: .category("userLogs"))
        #expect(store.title(category) == "사용자 로그")
    }
}
