import Foundation
import GlintCore
import GlintFakes
import Testing
@testable import GlintFeatures

@Suite struct BetaFourTests {
    @Test func safeDefaultsAndMigration() async throws {
        let d = TestDefaults.suite("beta4")
        let services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        let fresh = AppModel(services: services, mode: .fake, defaults: d)
        #expect(fresh.settings.preset == .safe && !fresh.updates.automatic)
        fresh.cleanup.startScan()
        await fresh.cleanup.awaitTask()
        let plan = await fresh.cleanup.plan()
        #expect(!plan.items.isEmpty)
        #expect(plan.items.allSatisfy { $0.method == .moveToTrash && $0.route == .direct })
        #expect(plan.estimatedBytes == fresh.cleanup.selectedBytes)
        d.set(false, forKey: "disposal.alwaysTrash")
        d.set(true, forKey: "cleanup.includeTrashInRecommended")
        d.set(["userLogs"], forKey: "cleanup.disabledCategories")
        d.set("en", forKey: "display.language")
        d.set(true, forKey: "updates.automatic")
        let migrated = AppModel(services: services, mode: .fake, defaults: d)
        #expect(migrated.settings.preset == .standard)
        #expect(migrated.cleanup.disabledCategories.contains("userLogs"))
        #expect(migrated.updates.automatic && d.string(forKey: "display.language") == "en")
        #expect(migrated.cleanup.enabledCategories.allSatisfy { $0.group != "trash" })
        migrated.settings.preset = .advanced
        #expect(migrated.cleanup.enabledCategories.contains { $0.group == "trash" })
        migrated.settings.preset = .safe
        #expect(!migrated.cleanup.includeTrashInRecommended && migrated.cleanup.alwaysTrash)
        #expect(CleanupPreset.read(d) == .safe)
    }

    @Test func filterAndRestoreBatch() async throws {
        let d = TestDefaults.suite("restore")
        let world = FakeWorld(sample: .standard)
        let services = Services.fake(timing: .instant, world: world)
        let cleanup = CleanupStore(services: services, defaults: d)
        cleanup.startScan()
        await cleanup.awaitTask()
        let plan = await cleanup.plan()
        for await _ in services.disposal.execute(plan) {}
        let store = HistoryStore(services: services, defaults: d)
        await store.load()
        let items = Array(store.matches.flatMap(\.items).filter(store.canPutBack).prefix(2))
        try #require(items.count == 2)
        store.search = items[0].path
        #expect(store.matches.flatMap(\.items).contains(items[0]))
        store.search = "missing-" + UUID().uuidString
        #expect(store.matches.isEmpty)
        store.search = ""
        await store.restoreBatch(items)
        #expect(items.allSatisfy { store.isRestored($0) })
        #expect(items.allSatisfy { world.item(at: $0.path) != nil })
        let cold = HistoryStore(services: services, defaults: d)
        await cold.load()
        #expect(items.allSatisfy { cold.isRestored($0) && !cold.canPutBack($0) })
    }

    @Test func channelPromotionAndSummary() async throws {
        let json = Data("""
        [
        {"tag_name":"v0.1.0","draft":false,"prerelease":false,"body":"Stable","assets":[{"name":"Glint-0.1.0-arm64.zip","size":1,"state":"uploaded"}]},
        {"tag_name":"v0.2.0-beta.1","draft":false,"prerelease":true,"body":"test@example.com","assets":[{"name":"Glint-0.2.0-beta.1-arm64.zip","size":1,"state":"uploaded"}]},
        {"tag_name":"v1.0.0","draft":false,"prerelease":false,"assets":[{"name":"Glint-notarized.zip","size":1,"state":"uploaded"}]}
        ]
        """.utf8)
        let stable = try GlintRelease.newest(in: json, includeBeta: false)
        let beta = try GlintRelease.newest(in: json, includeBeta: true)
        #expect(stable.preview == "Stable" && stable.beta == nil && beta.beta == 1)
        #expect(stable > (try #require(GlintRelease(tag: "v0.1.0-beta.4"))))
        let summary = SupportSummary.diagnostics(preset: .safe, access: .denied, history: nil, update: .available(beta))
        #expect(summary.contains("safe") && summary.contains("available") && !summary.contains("@") && !summary.contains("/"))
        let d = TestDefaults.suite("channel")
        let store = ReleaseStore(defaults: d, enabled: true) { beta }
        store.includeBeta = false
        await store.check(manual: true)
        #expect(store.banner == nil && store.state == .failed)
        store.includeBeta = true
        await store.check(manual: true)
        #expect(store.state == .available(beta))
        store.includeBeta = false
        #expect(store.state == .idle && store.checkedAt == nil)
    }

    @Test func baselineIsOptInAndCanBeForgotten() async throws {
        let d = TestDefaults.suite("map")
        let services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        let store = SpaceMapStore(services: services, defaults: d)
        await store.refreshTargets()
        store.startScan()
        await store.awaitTask()
        try #require(store.growth != nil && store.baseline == nil)
        store.saveBaseline()
        let cold = SpaceMapStore(services: services, defaults: d)
        #expect(cold.baseline != nil && cold.baseline == store.baseline)
        cold.forgetBaseline()
        #expect(SpaceMapStore(services: services, defaults: d).baseline == nil)
    }
}
