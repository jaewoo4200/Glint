import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Tool-backed junk rows (fakes)")
struct ToolRowFakeTests {
    static let udidA = "1F3A6C2E-8B4D-4E1F-9A7B-3C5D2E1F0A9B"
    static let udidB = "7C2D9E4F-1A3B-4C5D-8E6F-0A1B2C3D4E5F"
    static let imageID = "A7D2E9C4-6B1F-4E8A-9D3C-2F5B8E1A7C6D"
    static func devicePath(_ world: FakeWorld, _ udid: String) -> String { world.sample.path("~/Library/Developer/CoreSimulator/Devices/\(udid)") }
    static let imagePath = "/Library/Developer/CoreSimulator/Images/\(imageID).dmg"

    @Test func simulatorsAndRuntimesComeFromTheToolRows() throws {
        let world = FakeWorld()
        let result = Fixture.junk(world, categories: ["xcodeSimulators", "simulatorRuntimes"])
        let sims = try Fixture.category(result, "xcodeSimulators")
        #expect(sims.items.map(\.displayName) == ["iPhone 15", "iPad Air 11-inch (M2)"])   // by size
        #expect(sims.items.map(\.detail) == ["iOS 17.5", "iOS 17.5"])
        #expect(sims.items.allSatisfy { $0.isSmartSelected && !$0.candidate.needsAdmin })
        #expect(sims.items.first?.candidate.preferredDisposal == .tool(.simctlDelete(udids: [Self.udidA])))
        #expect(sims.totalBytes == 4_100_000_000 + 2_300_000_000 && sims.issues.total == 0)
        let runtimes = try Fixture.category(result, "simulatorRuntimes")
        #expect(runtimes.items.map(\.displayName) == ["iOS 17.5 (21F79)"])
        let runtime = try #require(runtimes.items.first)
        #expect(!runtime.isSmartSelected && runtime.detail == nil && !runtime.candidate.needsAdmin)
        #expect(runtime.candidate.path == Self.imagePath && runtime.allocatedBytes == 7_400_000_000)
        #expect(runtime.candidate.preferredDisposal == .tool(.simctlRuntimeDelete(identifier: Self.imageID, dryRun: false)))
    }

    @Test func disposingSimulatorRowsRunsSimctlAndRemovesTheirFolders() async throws {
        let world = FakeWorld()
        let sims = try Fixture.category(Fixture.junk(world, categories: ["xcodeSimulators"]), "xcodeSimulators")
        let disposal = FakeDisposal(world: world)
        let plan = await disposal.plan(sims.items.map(\.candidate), module: .cleanup, settings: DisposalSettings())
        #expect(plan.items.count == 2 && plan.items.allSatisfy { if case .tool = $0.method { true } else { false } })
        let events = try await collect(disposal.execute(plan), "tool rows")
        let results = events.compactMap { if case .item(let r) = $0 { r } else { nil } }
        #expect(results.map(\.outcome) == [.removed, .removed])
        #expect(world.calls.contains { if case .toolRun(.simctlDelete(let ids)) = $0 { ids == [Self.udidA] } else { false } })
        #expect(world.item(at: Self.devicePath(world, Self.udidA)) == nil && world.item(at: Self.devicePath(world, Self.udidB)) == nil)
        let after = try Fixture.category(Fixture.junk(world, categories: ["xcodeSimulators"]), "xcodeSimulators")
        #expect(after.items.isEmpty)   // the rows are gone from simctl's listing

        // A stale plan run again: the live runner re-lists and reports "changed since review"; nothing is freed twice,
        // and a row that was left alone is skipped, not failed (the engine and the fake agree since 2026-11-25).
        let again = try await collect(disposal.execute(plan), "stale").compactMap { if case .item(let r) = $0 { r } else { nil } }
        #expect(again.map(\.outcome) == [.skipped, .skipped] && again.allSatisfy { $0.freedBytes == 0 })
    }

    @Test func disposingTheRuntimeImageRunsSimctlRuntimeDelete() async throws {
        let world = FakeWorld()
        let runtimes = try Fixture.category(Fixture.junk(world, categories: ["simulatorRuntimes"]), "simulatorRuntimes")
        let disposal = FakeDisposal(world: world)
        let plan = await disposal.plan(runtimes.items.map(\.candidate), module: .cleanup, settings: DisposalSettings())
        let results = try await collect(disposal.execute(plan), "runtime").compactMap { if case .item(let r) = $0 { r } else { nil } }
        #expect(results.map(\.outcome) == [.removed])
        #expect(world.calls.contains { if case .toolRun(.simctlRuntimeDelete(let id, let dry)) = $0 { id == Self.imageID && !dry } else { false } })
        #expect(world.item(at: Self.imagePath) == nil)
    }

    @Test func whenSimctlFailsTheCategoriesReportAnIssueAndNothingIsRemoved() async throws {
        let failing = FakeWorld(failures: .toolFails)
        let result = Fixture.junk(failing, categories: ["xcodeSimulators", "simulatorRuntimes"])
        for id in ["xcodeSimulators", "simulatorRuntimes"] {
            let category = try Fixture.category(result, id)
            #expect(category.access == .readable && category.items.isEmpty && category.issues.other == 1, "\(id)")
        }
        // Items reviewed before simctl broke: the run fails and leaves folders and rows alone.
        let sims = try Fixture.category(Fixture.junk(FakeWorld(), categories: ["xcodeSimulators"]), "xcodeSimulators")
        let disposal = FakeDisposal(world: failing)
        let plan = await disposal.plan(sims.items.map(\.candidate), module: .cleanup, settings: DisposalSettings())
        let results = try await collect(disposal.execute(plan), "failing").compactMap { if case .item(let r) = $0 { r } else { nil } }
        #expect(results.map(\.outcome) == [.failed, .failed])
        #expect(failing.item(at: Self.devicePath(failing, Self.udidA)) != nil && failing.toolRows.count == FakeWorld().toolRows.count)
    }
}
