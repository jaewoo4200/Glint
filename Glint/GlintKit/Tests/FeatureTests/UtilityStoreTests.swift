import Darwin
import Foundation
import GlintCore
import GlintFakes
import Observation
@testable import GlintFeatures
import Testing

private actor RecordingAdvisor: CleanupAdvising {
    var received: [CleanupDigest] = []
    var questions: [String] = []
    let delayed: Bool
    private var waitingForFirstRequest: [CheckedContinuation<Void, Never>] = []
    init(delayed: Bool = false) { self.delayed = delayed }
    func advice(provider: AssistantProvider, model: String, key: String, digest: CleanupDigest, question: String) async throws -> String {
        received.append(digest)
        questions.append(question)
        for waiter in waitingForFirstRequest { waiter.resume() }
        waitingForFirstRequest = []
        if delayed { try await Task.sleep(for: .seconds(20)) }
        return "fixture advice"
    }
    var count: Int { received.count }

    /// Returns once the advisor has been asked (the store's request runs on its own task). Signalled by the request
    /// itself, so there is no polling interval or budget to tune.
    func firstRequest() async {
        guard received.isEmpty else { return }
        await withCheckedContinuation { waitingForFirstRequest.append($0) }
    }
}

@Suite struct UtilityStoreTests {
    /// Returns once the store's request is over, however long a busy machine takes (no polling budget to run out).
    private static func waitUntilIdle(_ store: AssistantStore) async {
        while store.isRunning {
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                withObservationTracking { _ = store.isRunning } onChange: { resume.resume() }
            }
        }
    }

    @Test func searchFindsKoreanAndEnglishWithoutTriggeringActions() {
        #expect(QuickSearchEntry.matching("CHROME").map(\.destination) == [.module(.cleanup)])
        #expect(QuickSearchEntry.matching("중복").map(\.destination) == [.module(.clutter)])
        #expect(QuickSearchEntry.matching("  FileVault  ").map(\.destination) == [.security])
        #expect(QuickSearchEntry.matching("복원").map(\.destination) == [.history])
        #expect(QuickSearchEntry.matching("openai").map(\.destination) == [.assistant])
        #expect(QuickSearchEntry.matching("없는 검색어").isEmpty)
        #expect(QuickSearchEntry.matching("").count == 9)
    }

    @Test func utilitySheetBlocksOtherCommandsAndDefersNavigationUntilDismissed() {
        let model = AppModel(services: .fake(), mode: .fake, defaults: TestDefaults.suite("utility-routing"))
        model.openUtility(.search)
        #expect(model.isShowingSheet && !model.canScan && !model.canOpenUtility)
        model.openUtility(.assistant)
        #expect(model.utilityPanel == .search)
        model.utilityDestination = .module(.clutter)
        #expect(model.selectedModule == .checkup)
        model.utilityPanel = nil
        model.utilityDidDismiss()
        #expect(model.selectedModule == .clutter)
        #expect(model.clutter.phase == .idle)
    }

    @Test(.timeLimit(.minutes(1))) func adviceRequiresReviewAndExplicitSendAndKeepsReviewedSnapshot() async throws {
        let advisor = RecordingAdvisor()
        let keys = FakeAssistantKeys()
        let defaults = TestDefaults.suite("assistant-consent")
        let store = AssistantStore(advisor: advisor, keys: keys, defaults: defaults)
        let digest = CleanupDigest(categories: [.init(name: "캐시", count: 2, bytes: 8192)])
        store.sendReviewed()
        #expect(await advisor.count == 0)
        store.model = "fixture-model"
        store.keyInput = "fixture-secret"
        await store.saveKey()
        #expect(store.keyInput.isEmpty)
        #expect(!defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains("fixture-secret") })
        store.question = "캐시부터 확인할까요?"
        store.review(digest)
        #expect(store.reviewedPreview?.contains(store.question) == true)
        #expect(await advisor.count == 0)
        #expect(store.reviewed == digest)
        store.sendReviewed()
        await Self.waitUntilIdle(store)
        #expect(await advisor.received == [digest])
        #expect(await advisor.questions == ["캐시부터 확인할까요?"])
        #expect(store.keyStatus == .saved)
        #expect(store.reply == "fixture advice" && !store.isRunning)
        store.provider = .anthropic
        #expect(store.model.isEmpty && store.reviewed == nil && store.reply == nil)
        store.model = "claude-fixture"
        store.provider = .openAI
        #expect(store.model == "fixture-model")
        await store.removeKey()
        #expect(await keys.read(.openAI) == nil)
        #expect(store.keyStatus == .absent)
    }

    @Test(.timeLimit(.minutes(1))) func cancellationDropsLateResponseAndProviderChangeInvalidatesConsent() async throws {
        let advisor = RecordingAdvisor(delayed: true), keys = FakeAssistantKeys()
        await keys.save("fixture", for: .openAI)
        let store = AssistantStore(advisor: advisor, keys: keys, defaults: TestDefaults.suite("assistant-cancel"))
        store.model = "fixture"
        store.review(CleanupDigest(categories: []))
        store.provider = .anthropic
        store.sendReviewed()
        #expect(await advisor.count == 0)
        store.provider = .openAI
        store.review(CleanupDigest(categories: []))
        store.sendReviewed()
        await advisor.firstRequest()
        store.provider = .anthropic
        try await Task.sleep(for: .milliseconds(20))
        #expect(!store.isRunning && store.reply == nil && store.reviewed == nil)
    }

    @Test(.timeLimit(.minutes(1))) func committingUnchangedBindingsDoesNotCancelAReviewedOrRunningQuestion() async throws {
        let advisor = RecordingAdvisor(delayed: true), keys = FakeAssistantKeys()
        await keys.save("fixture", for: .openAI)
        let store = AssistantStore(advisor: advisor, keys: keys, defaults: TestDefaults.suite("assistant-binding"))
        store.model = "fixture"
        store.review(CleanupDigest(categories: []))
        let question = store.question, model = store.model, provider = store.provider
        store.question = question; store.model = model; store.provider = provider
        #expect(store.reviewed != nil)
        store.sendReviewed()
        await advisor.firstRequest()
        store.question = question; store.model = model; store.provider = provider
        #expect(store.isRunning)
        store.cancel()
    }

    @Test func changingQuestionInvalidatesReviewAndLengthIsBounded() async {
        let advisor = RecordingAdvisor(), keys = FakeAssistantKeys()
        let store = AssistantStore(advisor: advisor, keys: keys, defaults: TestDefaults.suite("assistant-question"))
        await store.refreshKeyStatus()
        #expect(store.keyStatus == .absent)
        store.model = "fixture"
        store.review(CleanupDigest(categories: []))
        #expect(store.reviewed != nil)
        store.question = "새로운 질문"
        #expect(store.reviewed == nil)
        store.sendReviewed()
        #expect(await advisor.count == 0)
        store.question = String(repeating: "가", count: 2001)
        store.review(CleanupDigest(categories: []))
        #expect(store.reviewed == nil && store.message != nil)
    }

    @Test func restorePermissionErrorsAreNotMisreportedAsMissing() {
        #expect(HistoryStore.isAccessError(.permissionDenied(path: "/fixture", posixCode: EPERM)))
        #expect(HistoryStore.isAccessError(.posix(code: EACCES, operation: "rename", path: "/fixture")))
        #expect(!HistoryStore.isAccessError(.permissionDenied(path: "/fixture", posixCode: EEXIST)))
        #expect(!HistoryStore.isAccessError(.notFound(path: "/fixture")))
    }
}
