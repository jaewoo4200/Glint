import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// SelfRemovalStore over the fake world: plan → sheet → run, the option, a partial failure that keeps Glint running,
/// the development-build skip, and the sheet's words.
@Suite struct SelfRemovalStoreTests {
    private func makeStore(world: FakeWorld = FakeWorld(), remover: FakeSelfRemover? = nil) -> (SelfRemovalStore, FakeSelfRemover) {
        var services = Services.fake(timing: .instant, world: world)
        let fake = remover ?? FakeSelfRemover(world: world)
        services.selfRemoval = fake
        return (SelfRemovalStore(services: services), fake)
    }

    @Test func prepareShowsThePlanWithTheOptionOnByDefaultAndChangesNothing() async {
        // Arrange
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let (store, fake) = makeStore(world: world)

        // Act
        await store.prepare()

        // Assert
        #expect(store.removeSettingsAndHistory)
        #expect(store.phase == .confirming && store.isSheetPresented)
        #expect(store.plan?.dataItems.map(\.kind) == [.supportFolder, .caches])
        #expect(store.plan?.unregistersHelper == true)
        #expect(world.helperStatus == .enabled)
        #expect(!world.isRemoved("/Applications/Glint.app"))
        #expect(fake.quitCount == 0)
    }

    @Test func cancelClosesTheSheetAndRunsNothing() async {
        // Arrange
        let world = FakeWorld()
        let (store, fake) = makeStore(world: world)
        await store.prepare()

        // Act
        store.cancel()
        await store.confirm(isBusy: false)

        // Assert
        #expect(store.phase == .idle && store.plan == nil && !store.isSheetPresented)
        #expect(!world.isRemoved("/Applications/Glint.app"))
        #expect(fake.quitCount == 0)
    }

    @Test func confirmRunsThePlanUnregistersTheHelperAndQuits() async {
        // Arrange
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let (store, fake) = makeStore(world: world)
        await store.prepare()

        // Act
        await store.confirm(isBusy: false)

        // Assert
        #expect(store.phase == .done)
        #expect(store.report?.quits == true && store.remaining.isEmpty)
        #expect(store.ending == .quitting)
        #expect(world.helperStatus == .notRegistered)
        #expect(world.isRemoved("/Applications/Glint.app") && world.isRemoved(world.sample.supportDirectory))
        #expect(fake.quitCount == 1)
        #expect(store.currentStep == .quit)
    }

    @Test func optionOffKeepsSettingsAndHistory() async {
        // Arrange
        let world = FakeWorld()
        let (store, fake) = makeStore(world: world)
        store.removeSettingsAndHistory = false

        // Act
        await store.prepare()
        await store.confirm(isBusy: false)

        // Assert
        #expect(store.plan?.dataItems.isEmpty == true && store.plan?.keptItems.count == 2)
        #expect(!world.isRemoved(world.sample.supportDirectory))
        #expect(fake.preferencesClearCount == 0)
        #expect(world.isRemoved("/Applications/Glint.app"))
    }

    @Test func aPartialFailureSaysWhatStayedAndDoesNotQuit() async {
        // Arrange
        let world = FakeWorld()
        let (store, fake) = makeStore(world: world, remover: FakeSelfRemover(world: world, failing: [.appBundle]))
        await store.prepare()

        // Act
        await store.confirm(isBusy: false)

        // Assert
        #expect(store.phase == .done && store.isSheetPresented)
        #expect(store.remaining.map(\.subject) == [.item(.appBundle)])
        #expect(fake.quitCount == 0)
        #expect(SettingsSelfRemovalSheet.failureDetail(store.remaining[0]) == "/Applications/Glint.app · 휴지통으로 옮기지 못했어요. 직접 휴지통으로 옮겨 주세요.")
        #expect(store.ending == .failed)
        store.dismiss()
        #expect(store.phase == .idle && !store.isSheetPresented)
    }

    @Test func aDevelopmentBuildPlanKeepsTheAppAndSaysWhy() async {
        // Arrange
        let world = FakeWorld()
        let (store, _) = makeStore(world: world, remover: FakeSelfRemover(world: world, bundlePath: "/x/Build/Products/Debug/Glint.app"))

        // Act
        await store.prepare()

        // Assert
        #expect(store.plan?.appBundle == nil)
        #expect(store.plan?.bundleSkip == .developmentBuild)
        #expect(SettingsSelfRemovalCopy.skip(.developmentBuild) == "개발 빌드라서 휴지통으로 옮기지 않아요.")
    }

    @Test func theSheetSaysTheHistoryGoesWithTheData() async {
        // Arrange
        let (store, _) = makeStore()

        // Act
        await store.prepare()
        let on = SettingsSelfRemovalCopy.confirmMessage(store.plan!)
        var off = store.plan!
        off.options.removeSettingsAndHistory = false

        // Assert
        #expect(on.contains("되돌리던 내역도 함께 사라져요"))
        #expect(SettingsSelfRemovalCopy.confirmMessage(off).contains("그대로 남겨 둬요"))
    }

    @Test func theAppModelOwnsOneStore() {
        // Arrange / Act
        let model = AppModel(services: .fake(), mode: .fake, defaults: TestDefaults.suite("selfRemoval"))

        // Assert
        #expect(model.selfRemoval.phase == .idle)
        #expect(model.selfRemoval.removeSettingsAndHistory)
    }
}
