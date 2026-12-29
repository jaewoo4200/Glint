import Foundation
@testable import GlintCore
import Testing

/// The pure parts of the live purgeable recovery: the raw-to-model adapters and the progress bookkeeping. The private
/// CoreServices entry points are never called here.
@Suite struct PurgeableRecoveryTests {
    @Test func estimateReadsZeroAndNegativeAsNothing() {
        #expect(PurgeableSpaceRecovery.estimateBytes(raw: 8_301_490_300) == 8_301_490_300)
        #expect(PurgeableSpaceRecovery.estimateBytes(raw: 0) == 0)
        #expect(PurgeableSpaceRecovery.estimateBytes(raw: -1) == 0)
    }

    @Test func targetIsCurrentAvailablePlusRequestSaturating() {
        #expect(PurgeableSpaceRecovery.targetAvailable(current: 29_000_000_000, requested: 1_000_000_000) == 30_000_000_000)
        #expect(PurgeableSpaceRecovery.targetAvailable(current: 5, requested: -10) == 5)
        #expect(PurgeableSpaceRecovery.targetAvailable(current: .max - 1, requested: 10) == .max)
    }

    @Test func resultClampsTheAfterReading() {
        let ok = PurgeableSpaceRecovery.result(reachedTarget: true, availableAfter: 30_100_000_000, errorDescription: nil)
        #expect(ok == PurgeableSpaceRecovery.Result(reachedTarget: true, availableAfter: 30_100_000_000))
        let failed = PurgeableSpaceRecovery.result(reachedTarget: false, availableAfter: -3, errorDescription: "purge failed")
        #expect(failed.availableAfter == 0)
        #expect(failed.errorDescription == "purge failed")
    }

    @Test func pollsReportOnlyGrowthAndStayMonotonic() {
        var book = PurgeableSpaceRecovery.Bookkeeping(availableBefore: 1_000)
        #expect(book.poll(available: 1_000) == nil)
        #expect(book.poll(available: 900) == nil)
        #expect(book.poll(available: 1_400) == PurgeableRecoveryProgress(recoveredBytes: 400, finished: false))
        #expect(book.poll(available: 1_300) == nil)
        #expect(book.poll(available: 1_400) == nil)
        #expect(book.poll(available: 1_700) == PurgeableRecoveryProgress(recoveredBytes: 700, finished: false))
        #expect(book.reported == 700)
    }

    @Test func completionReportsTheMeasuredGainOnce() {
        var book = PurgeableSpaceRecovery.Bookkeeping(availableBefore: 1_000)
        _ = book.poll(available: 1_800)
        #expect(book.complete(availableAfter: 1_600) == PurgeableRecoveryProgress(recoveredBytes: 600, finished: true))
        #expect(book.finished)
        #expect(book.complete(availableAfter: 2_000) == nil)
        #expect(book.poll(available: 3_000) == nil)
    }

    @Test func completionNeverReportsALoss() {
        var book = PurgeableSpaceRecovery.Bookkeeping(availableBefore: 1_000)
        #expect(book.complete(availableAfter: 0) == PurgeableRecoveryProgress(recoveredBytes: 0, finished: true))
    }

    @Test func missingSymbolsLeaveRecoveryUnavailable() async {
        let missing = PurgeableSpaceRecovery(symbols: .init(estimate: 1, start: 2, cancel: 3, purge: 0))
        #expect(!missing.isAvailable)
        #expect(await missing.estimate(volumePath: "/") == nil)
        var events: [PurgeableRecoveryProgress] = []
        for await progress in missing.recover(volumePath: "/", requestedBytes: 1) { events.append(progress) }
        #expect(events.isEmpty)
        #expect(PurgeableSpaceRecovery(symbols: .init(estimate: 1, start: 2, cancel: 3, purge: 4)).isAvailable)
    }
}
