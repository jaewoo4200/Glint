import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// A SelfRemoving double whose run stops after its first step until the test opens the gate. `finishes: false` ends
/// the stream without a `.finished` event (a cancelled or broken run).
nonisolated struct GatedSelfRemover: SelfRemoving {
    let started: AsyncStream<Void>.Continuation
    let gate: AsyncStream<Void>
    var finishes = true
    var executeCalls: AsyncStream<Void>.Continuation?

    func plan(options: SelfRemovalOptions) async -> SelfRemovalPlan {
        SelfRemovalPlan(options: options, unregistersHelper: false, assistantKeys: [], dataItems: [], keptItems: [],
                        appBundle: nil, bundleSkip: .developmentBuild, refusals: [:])
    }

    func execute(_ plan: SelfRemovalPlan) -> AsyncStream<SelfRemovalEvent> {
        executeCalls?.yield()
        let (stream, continuation) = AsyncStream.makeStream(of: SelfRemovalEvent.self)
        let finishes = finishes, started = started, gate = gate
        let task = Task {
            continuation.yield(.step(.helper))
            continuation.yield(.result(SelfRemovalResult(subject: .notices, outcome: .done(trashedPath: nil))))
            started.yield()
            for await _ in gate { break }
            if finishes { continuation.yield(.finished(SelfRemovalReport(results: [], quits: true))) }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// The self removal against the rest of the app: quitting waits for it, it does not start under another run, and a
/// run that ends without quitting says so instead of claiming Glint is quitting.
@Suite struct SelfRemovalRunGuardTests {
    private func makeModel(_ remover: GatedSelfRemover) -> AppModel {
        var services = Services.fake(timing: .instant)
        services.selfRemoval = remover
        return AppModel(services: services, mode: .fake, defaults: TestDefaults.suite("selfRemovalGuard"))
    }

    @Test func aRunningSelfRemovalCountsAsARunUntilItFinishes() async {
        // Arrange
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let (gate, gateContinuation) = AsyncStream.makeStream(of: Void.self)
        let model = makeModel(GatedSelfRemover(started: startedContinuation, gate: gate))
        await model.selfRemoval.prepare()
        #expect(!model.isRunningAnything)

        // Act
        let run = Task { await model.selfRemoval.confirm(isBusy: false) }
        for await _ in started { break }
        let whileRunning = model.isRunningAnything
        gateContinuation.finish()
        await run.value

        // Assert
        #expect(whileRunning)
        #expect(model.selfRemoval.phase == .done)
        #expect(!model.isRunningAnything)
    }

    @Test func confirmRefusesToStartWhileAnotherRunIsInProgress() async {
        // Arrange
        let (_, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let (gate, _) = AsyncStream.makeStream(of: Void.self)
        let (calls, callsContinuation) = AsyncStream.makeStream(of: Void.self)
        var remover = GatedSelfRemover(started: startedContinuation, gate: gate)
        remover.executeCalls = callsContinuation
        let model = makeModel(remover)
        await model.selfRemoval.prepare()

        // Act
        await model.selfRemoval.confirm(isBusy: true)
        callsContinuation.finish()
        var executed = 0
        for await _ in calls { executed += 1 }

        // Assert
        #expect(model.selfRemoval.phase == .confirming)
        #expect(model.selfRemoval.plan != nil)
        #expect(executed == 0)
        #expect(SettingsSelfRemovalCopy.busyFooter.hasSuffix("요."))
    }

    @Test func aRunThatEndsWithoutQuittingIsShownAsInterrupted() async {
        // Arrange: the stream ends without a report
        let (_, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let (gate, gateContinuation) = AsyncStream.makeStream(of: Void.self)
        gateContinuation.finish()
        let model = makeModel(GatedSelfRemover(started: startedContinuation, gate: gate, finishes: false))
        let store = model.selfRemoval
        await store.prepare()

        // Act
        await store.confirm(isBusy: false)

        // Assert
        #expect(store.phase == .done)
        #expect(store.report?.quits == false && store.remaining.isEmpty)
        #expect(store.ending == .interrupted)
        #expect(store.completed.map(\.subject) == [.notices])
        #expect(!SettingsSelfRemovalCopy.interruptedMessage.contains("모두 정리했어요"))
    }

    @Test func theFailedMessageLeavesTheAdviceToEachRow() {
        // Arrange / Act
        let message = SettingsSelfRemovalCopy.failedMessage

        // Assert
        #expect(!message.contains("휴지통으로 옮겨 주세요"))
        #expect(SettingsSelfRemovalCopy.failure(.trash("EACCES")).contains("직접 휴지통으로 옮겨 주세요"))
        #expect(SettingsSelfRemovalCopy.failure(.helperStillRegistered).contains("로그인 항목"))
        #expect(SettingsSelfRemovalCopy.failure(.helperUnconfirmed).hasSuffix("요."))
        #expect(SettingsSelfRemovalCopy.refusal(.unreadable).hasSuffix("요."))
    }

    @Test func aSizeThatCouldNotBeMeasuredIsShownAsUnknown() {
        // Arrange
        let fingerprint = Fingerprint(fsid: 1, inode: 2, fileType: 0, allocatedBytes: 4096, mtimeNanoseconds: 0, linkCount: 1,
                                      ownerUID: 501, flags: 0, birthtimeNanoseconds: 0)
        let unknown = SelfRemovalItem(kind: .caches, path: "/Users/me/Library/Caches/x", bytes: 4096, fingerprint: fingerprint,
                                      sizeUnknown: true)
        let known = SelfRemovalItem(kind: .caches, path: "/Users/me/Library/Caches/x", bytes: 4096, fingerprint: fingerprint)

        // Act / Assert
        #expect(SettingsSelfRemovalCopy.size(unknown) == "크기를 알 수 없어요")
        #expect(SettingsSelfRemovalCopy.size(known) == ByteCountText.text(4096))
        // A total is shown only when every item was measured (a sum with an unmeasured folder would read too small).
        #expect(SettingsSelfRemovalCopy.size(of: [known, known]) == ByteCountText.text(8192))
        #expect(SettingsSelfRemovalCopy.size(of: [known, unknown]) == "크기를 알 수 없어요")
    }
}
