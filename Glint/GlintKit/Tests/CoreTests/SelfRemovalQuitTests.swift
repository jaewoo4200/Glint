import Foundation
@testable import GlintCore
import Synchronization
import Testing

/// The last step of Glint 제거: a process-local flag first (no UserDefaults write), then every window made
/// non-restorable, then terminate. The live quit and the preference clearing are guarded so a test process can
/// never quit or clear real preferences (review 2026-11-14 finding 31).
@Suite struct SelfRemovalQuitTests {
    /// What the injected steps saw, in order.
    final class Steps: Sendable {
        private let log = Mutex<[String]>([])
        func note(_ step: String) { log.withLock { $0.append(step) } }
        var all: [String] { log.withLock { $0 } }
    }

    private static func quit(isTestProcess: Bool, flag: RemovalQuitFlag, steps: Steps) -> SelfRemovalQuit {
        SelfRemovalQuit(isTestProcess: isTestProcess, flag: flag,
                        disableRestoration: { steps.note(flag.isSet ? "restoration off (flag set)" : "restoration off") },
                        terminate: { steps.note(flag.isSet ? "terminate (flag set)" : "terminate") })
    }

    @Test func theQuitSetsTheFlagThenTurnsRestorationOffThenTerminates() async {
        // Arrange
        let flag = RemovalQuitFlag()
        let steps = Steps()
        let quit = Self.quit(isTestProcess: false, flag: flag, steps: steps)

        // Act
        let quitted = await quit()

        // Assert
        #expect(quitted)
        #expect(flag.isSet)
        #expect(steps.all == ["restoration off (flag set)", "terminate (flag set)"])
    }

    @Test func inATestProcessTheQuitDoesNothing() async {
        // Arrange
        let flag = RemovalQuitFlag()
        let steps = Steps()
        let quit = Self.quit(isTestProcess: true, flag: flag, steps: steps)

        // Act
        let quitted = await quit()

        // Assert
        #expect(!quitted)
        #expect(!flag.isSet)
        #expect(steps.all.isEmpty)
    }

    @Test func theLiveQuitKnowsItRunsInATestProcessAndLeavesTheSharedFlagAlone() async throws {
        // Arrange: the guard is checked BEFORE anything live is called. Without it the call below would set the flag
        // and terminate the test runner, so a broken guard must stop the test here.
        try #require(SelfRemovalQuit.live.isTestProcess)

        // Act
        await ServicesFactory.quitApp()
        await ServicesFactory.prepareForQuit()

        // Assert
        #expect(!RemovalQuitFlag.shared.isSet)
    }

    @Test func preparingForTheQuitTurnsRestorationOffButNeverQuitsOrSetsTheFlag() async {
        // Arrange
        let flag = RemovalQuitFlag()
        let steps = Steps()
        let quit = Self.quit(isTestProcess: false, flag: flag, steps: steps)
        let guarded = Self.quit(isTestProcess: true, flag: flag, steps: steps)

        // Act
        await guarded.prepare()
        let afterGuarded = steps.all
        await quit.prepare()

        // Assert: a test process does nothing; the app only turns restoration off (the run may still fail and stay open)
        #expect(afterGuarded.isEmpty)
        #expect(steps.all == ["restoration off"])
        #expect(!flag.isSet)
    }

    @Test func thePreferenceClearingRunsOnlyOutsideATestProcess() async {
        // Arrange
        let cleared = Mutex(0)
        let guarded = PreferencesDomainClearing(isTestProcess: true) { cleared.withLock { $0 += 1 } }
        let unguarded = PreferencesDomainClearing(isTestProcess: false) { cleared.withLock { $0 += 1 } }

        // Act
        let guardedRan = await guarded()
        let unguardedRan = await unguarded()

        // Assert
        #expect(!guardedRan && unguardedRan)
        #expect(cleared.withLock { $0 } == 1)
    }

    @Test func theLivePreferenceClearingKnowsItRunsInATestProcess() async throws {
        // Arrange: checked BEFORE the live call. Without the guard the call below would clear Glint's real
        // preferences domain, so a broken guard must stop the test here.
        try #require(PreferencesDomainClearing.live.isTestProcess)

        // Act / Assert: guarded, so nothing is cleared and the call says so
        #expect(await PreferencesDomainClearing.live() == false)
        await ServicesFactory.clearPreferences()
    }

    @Test func theFlagStartsClearAndStaysSet() {
        // Arrange
        let flag = RemovalQuitFlag()
        let before = flag.isSet

        // Act
        flag.set()
        flag.set()

        // Assert
        #expect(!before && flag.isSet)
    }
}
