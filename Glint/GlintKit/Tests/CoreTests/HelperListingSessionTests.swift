import Foundation
@testable import GlintCore
import Testing

/// A helper that reports itself enabled and then says nothing until released (a hung daemon).
actor SilentHelper: PrivilegedRunning {
    private(set) var requests: [HelperRequest] = []
    private(set) var statusCalls = 0
    private var waitingForRequest: [CheckedContinuation<Void, Never>] = []
    private var held: [CheckedContinuation<HelperReply.Outcome, Never>] = []

    func status() async -> HelperStatus {
        statusCalls += 1
        return .enabled
    }
    func register() async -> HelperStatus { .enabled }
    func unregister() async -> HelperStatus { .notRegistered }
    func openApprovalSettings() async {}

    func perform(_ request: HelperRequest) async -> HelperReply.Outcome {
        requests.append(request)
        for waiter in waitingForRequest { waiter.resume() }
        waitingForRequest = []
        return await withCheckedContinuation { held.append($0) }
    }

    /// Returns once a request has arrived (signalled by the request itself: no polling).
    func firstRequest() async {
        guard requests.isEmpty else { return }
        await withCheckedContinuation { waitingForRequest.append($0) }
    }

    /// Lets every held request end, so no task stays suspended after the test.
    func release() {
        for continuation in held { continuation.resume(returning: .failed(reason: "released", exitStatus: nil)) }
        held = []
    }
}

/// One scan's use of the helper's listing (review of sweep item 14): a helper that says nothing costs the scan one
/// deadline, not one per directory; a cancelled scan stops waiting at once; and the denials the helper answered for
/// leave the issue list with their paths.
@Suite struct HelperListingSessionTests {
    @Test(.timeLimit(.minutes(1)))
    func aHelperThatNeverAnswersIsGivenUpAfterOneDeadlineAndNotAskedAgain() async {
        // Arrange: the helper never answers, so only the deadline can end the wait
        let helper = SilentHelper()
        let session = HelperListingSession(privileged: helper, deadline: .milliseconds(1))

        // Act
        let caches = await session.entries(of: "/Library/Caches")
        let logs = await session.entries(of: "/Library/Logs")

        // Assert: nothing listed, and the second directory was never sent
        #expect(caches == nil && logs == nil)
        #expect(await helper.requests == [.list(directory: "/Library/Caches")])
        #expect(await helper.statusCalls == 1)
        await helper.release()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledScanStopsWaitingForTheHelperAndAsksNothingMore() async {
        // Arrange: a deadline far beyond the test, so only the cancellation can end the wait
        let helper = SilentHelper()
        let session = HelperListingSession(privileged: helper, deadline: .seconds(3_600))
        let waiting = Task { await session.entries(of: "/Library/Caches") }
        await helper.firstRequest()

        // Act
        waiting.cancel()
        let listed = await waiting.value
        let afterwards = await session.entries(of: "/Library/Logs")

        // Assert
        #expect(listed == nil && afterwards == nil)
        #expect(await helper.requests.count == 1)
        await helper.release()
    }

    @Test func aScanCancelledBeforeItAsksSendsNothing() async {
        // Arrange
        let helper = SilentHelper()
        let session = HelperListingSession(privileged: helper)
        let scan = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await session.entries(of: "/Library/Caches")
        }

        // Act
        let listed = await scan.value

        // Assert: neither the status nor a listing was asked for
        #expect(listed == nil)
        #expect(await helper.requests.isEmpty)
        #expect(await helper.statusCalls == 0)
    }

    @Test func theDenialsTheHelperAnsweredForLeaveTheIssuesWithTheirPaths() {
        // Arrange: one child's walk hit a permission denial and a vanished file
        var issues = ScanIssues()
        issues.record(.permissionDenied, path: "/Library/Caches/com.locked.cache/secret")
        issues.record(.vanished, path: "/Library/Caches/com.locked.cache/gone.tmp")

        // Act
        let kept = JunkScanner.withoutPermissionDenials(issues, deniedSamplePaths: ["/Library/Caches/com.locked.cache/secret"])

        // Assert: the vanished file is still reported, the denied path is not
        #expect(kept.permissionDenied == 0 && kept.vanished == 1)
        #expect(kept.samplePaths == ["/Library/Caches/com.locked.cache/gone.tmp"])
    }

    @Test func whenOnlyDenialsWereRecordedNoPathStays() {
        // Arrange
        var issues = ScanIssues()
        issues.record(.permissionDenied, path: "/Library/Caches/com.locked.cache")

        // Act
        let kept = JunkScanner.withoutPermissionDenials(issues, deniedSamplePaths: ["/Library/Caches/com.locked.cache"])

        // Assert
        #expect(kept.total == 0 && kept.samplePaths.isEmpty)
    }
}
