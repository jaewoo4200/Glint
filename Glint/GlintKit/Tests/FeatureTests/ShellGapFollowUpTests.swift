import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// Sweep 2026-11-15 items 2 and 16 on the screens, and the design-system review follow-ups (2026-11-15 track D,
/// findings 2 and 8): the app details' architecture label, a notice tapped before Glint listened, the Glint 제거
/// sheet's wording built from the plan, and the 잡동사니 table's lock mark.
@Suite struct ShellGapFollowUpTests {
    private static func plan(helper: Bool, keys: [AssistantProvider]) -> SelfRemovalPlan {
        SelfRemovalPlan(options: SelfRemovalOptions(), unregistersHelper: helper, assistantKeys: keys, dataItems: [],
                        keptItems: [], appBundle: nil, bundleSkip: nil, refusals: [:])
    }

    // MARK: Item 2: architecture

    @Test("the details label names each architecture in Korean and shows nothing when unknown")
    func architectureLabels() {
        #expect(AppsCopy.architecture(.universal) == "유니버설")
        #expect(AppsCopy.architecture(.appleSilicon) == "Apple 실리콘")
        #expect(AppsCopy.architecture(.intel) == "Intel")
        #expect(AppsCopy.architecture(.unknown) == nil)
        #expect(AppsCopy.architecture(nil) == nil)
    }

    @Test("the details line reads version · architecture · vendor and skips what is missing")
    func detailLine() throws {
        // Arrange
        let apps = SampleData.standard.apps
        let calculator = try #require(apps.first { $0.bundleID == "com.apple.calculator" })
        let figma = try #require(apps.first { $0.bundleID == "com.figma.desktop" })

        // Act
        let withArchitecture = AppsCopy.detailLine(calculator)
        let without = AppsCopy.detailLine(figma)

        // Assert
        #expect(withArchitecture == "버전 11.0 · 유니버설 · Apple")
        #expect(without == "버전 125.6 · Figma, Inc.")
    }

    @Test("the sample apps cover every architecture, unknown included")
    func sampleAppsCoverEveryArchitecture() {
        let found = Set(SampleData.standard.apps.map { $0.architecture ?? .unknown })
        #expect(found == Set(AppArchitecture.allCases))
    }

    // MARK: Item 16: a tap that launched Glint

    @Test("a notice tapped before the alerts store listened still opens its module, once")
    func tapBeforeStartRoutesOnce() async {
        // Arrange
        let world = FakeWorld(sample: .standard)
        let services = Services.fake(timing: .instant, world: world)
        services.notices.install()
        let model = AppModel(services: services, mode: .fake, defaults: TestDefaults.suite("alerts-launch"))
        model.select(.applications)
        world.simulateNoticeActivation(.trashSize)

        // Act
        model.alerts.start()
        defer { model.alerts.stop() }
        for _ in 0..<1_000 where model.selectedModule != .cleanup { await Task.yield() }
        let routed = model.selectedModule
        let requests = model.mainWindowRequest
        let late = services.notices.activations()
        world.simulateNoticeActivation(.lowDiskSpace)

        // Assert: routed once; a later listener does not get the held tap again, only the new one
        #expect(routed == .cleanup)
        #expect(requests == 1)
        var iterator = late.makeAsyncIterator()
        #expect(await iterator.next() == .lowDiskSpace)
    }

    // MARK: Follow-up finding 2: the Glint 제거 wording follows the plan

    @Test("helper and keys: both are named as what cannot be undone")
    func hintHelperAndKeys() {
        let plan = Self.plan(helper: true, keys: [.openAI])
        let hint = SettingsSelfRemovalCopy.confirmHint(plan)
        #expect(hint == "휴지통으로 옮긴 항목은 다시 꺼낼 수 있지만, 헬퍼 해제와 키 삭제는 되돌릴 수 없어요")
        #expect(SettingsSelfRemovalCopy.confirmMessage(plan).hasSuffix(" " + hint + "."))
    }

    @Test("helper only: only the helper is named")
    func hintHelperOnly() {
        let plan = Self.plan(helper: true, keys: [])
        let hint = SettingsSelfRemovalCopy.confirmHint(plan)
        #expect(hint == "휴지통으로 옮긴 항목은 다시 꺼낼 수 있지만, 헬퍼 해제는 되돌릴 수 없어요")
        #expect(SettingsSelfRemovalCopy.confirmMessage(plan).hasSuffix(" " + hint + "."))
    }

    @Test("keys only: only the keys are named")
    func hintKeysOnly() {
        let plan = Self.plan(helper: false, keys: [.openAI, .anthropic])
        let hint = SettingsSelfRemovalCopy.confirmHint(plan)
        #expect(hint == "휴지통으로 옮긴 항목은 다시 꺼낼 수 있지만, 키 삭제는 되돌릴 수 없어요")
        #expect(SettingsSelfRemovalCopy.confirmMessage(plan).hasSuffix(" " + hint + "."))
    }

    @Test("neither: the sentence ends after the Trash clause")
    func hintNeither() {
        let plan = Self.plan(helper: false, keys: [])
        let hint = SettingsSelfRemovalCopy.confirmHint(plan)
        #expect(hint == "휴지통으로 옮긴 항목은 다시 꺼낼 수 있어요")
        #expect(!SettingsSelfRemovalCopy.confirmMessage(plan).contains("되돌릴 수 없어요"))
        #expect(SettingsSelfRemovalCopy.confirmMessage(plan).hasSuffix(" " + hint + "."))
    }

    // MARK: Follow-up finding 8: what the views pass

    @Test("the Glint 제거 sheet hands VoiceOver the plan's own hint")
    func sheetUsesThePlanHint() {
        for (helper, keys) in [(true, [AssistantProvider.openAI]), (true, []), (false, [.anthropic]), (false, [])] {
            let plan = Self.plan(helper: helper, keys: keys)
            #expect(SettingsSelfRemovalSheet.destructiveHint(for: plan) == SettingsSelfRemovalCopy.confirmHint(plan))
        }
    }

    @Test("the 잡동사니 review table puts a locked row's lock in the checkbox")
    func clutterTableLockMark() {
        #expect(ClutterReviewView.tableLockMark == .inCheckbox)
    }
}
