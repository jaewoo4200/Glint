import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Self removal fake")
struct SelfRemovalFakeTests {
    private func drain(_ stream: AsyncStream<SelfRemovalEvent>) async -> SelfRemovalReport? {
        var report: SelfRemovalReport?
        for await event in stream { if case .finished(let r) = event { report = r } }
        return report
    }

    @Test func planListsTheSampleLocationsThatExist() async {
        // Arrange
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let remover = FakeSelfRemover(world: world)

        // Act
        let plan = await remover.plan(options: SelfRemovalOptions())

        // Assert
        #expect(plan.dataItems.map(\.kind) == [.supportFolder, .caches])
        #expect(plan.appBundle?.path == "/Applications/Glint.app")
        #expect(plan.unregistersHelper)
        #expect(plan.trashBytes > 42_000_000)
    }

    @Test func runMovesIntoTheWorldTrashUnregistersAndCountsTheQuit() async throws {
        // Arrange
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let keys = FakeAssistantKeys()
        await keys.save("k", for: .openAI)
        let remover = FakeSelfRemover(world: world, keys: keys)
        let plan = await remover.plan(options: SelfRemovalOptions())

        // Act
        let report = try #require(await drain(remover.execute(plan)))

        // Assert
        #expect(!report.hasFailures)
        #expect(remover.quitCount == 1)
        #expect(remover.preferencesClearCount == 1)
        #expect(world.helperStatus == .notRegistered)
        #expect(await keys.contains(.openAI) == false)
        #expect(world.isRemoved("/Applications/Glint.app"))
        #expect(world.isRemoved(world.sample.supportDirectory))
    }

    @Test func aFailingKindStaysAndBlocksTheQuit() async throws {
        // Arrange
        let world = FakeWorld()
        let remover = FakeSelfRemover(world: world, failing: [.caches])
        let plan = await remover.plan(options: SelfRemovalOptions())

        // Act
        let report = try #require(await drain(remover.execute(plan)))

        // Assert
        #expect(report.failures.map(\.subject) == [.item(.caches)])
        #expect(remover.quitCount == 0)
        #expect(!world.isRemoved(world.sample.path("~/Library/Caches/" + AppPaths.bundleID)))
    }

    @Test func aDevelopmentBundleIsSkipped() async {
        // Arrange
        let remover = FakeSelfRemover(world: FakeWorld(), bundlePath: "/Users/me/Build/Products/Debug/Glint.app")

        // Act
        let plan = await remover.plan(options: SelfRemovalOptions(removeSettingsAndHistory: false))

        // Assert
        #expect(plan.appBundle == nil)
        #expect(plan.bundleSkip == .developmentBuild)
        #expect(plan.dataItems.isEmpty)
        #expect(plan.keptItems.count == 2)
    }
}
