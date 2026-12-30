import Foundation
import Testing
@testable import GlintCore

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["GLINT_CLUTTER_BENCH"] == "1"))
struct ClutterSpeedTests {
    @Test func smallFilesAndMatchingSizes() async throws {
        let h = try DiskScannerTests.Harness()
        let home = try h.fx.dir("home")
        let largeRun = ProcessInfo.processInfo.environment["GLINT_CLUTTER_LARGE"] == "1"
        let folders = largeRun ? 1_598 : 1_000
        let perFolder = largeRun ? 500 : 40
        let total = folders * perFolder + 1_000
        for i in 0..<folders {
            let d = home.appending(path: "Folder-\(i)")
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: false)
            for j in 0..<perFolder {
                try Data().write(to: d.appending(path: "\(j).txt"))
            }
        }
        for j in 0..<1000 {
            try h.fx.file("home/candidates/item-\(j)", bytes: 4096, fill: UInt8(j % 100))
        }
        let scanner = ClutterScanner(policy: h.policy)
        for duplicateScan in [false, true] {
            var request = ClutterRequest(duplicateMinimumBytes: 4096, findDuplicates: duplicateScan, ignore: .empty())
            for trial in 1...3 {
                let session = ClutterSession()
                request.session = session
                let start = ContinuousClock.now
                var count = -1
                var seen = 0
                for await event in scanner.scan(request) {
                    if case .progress(let p) = event { seen = p.filesSeen }
                    if case .finished(let result) = event { count = result.duplicateGroups.count }
                }
                #expect(seen == total)
                #expect(count == (duplicateScan ? 100 : 0))
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                print("ClutterBench files=\(seen) duplicates=\(duplicateScan) trial=\(trial) groups=\(count) reused=\(session.reused) wall=\(start.duration(to: .now)) peakProcessRSS=\(usage.ru_maxrss)")
                if duplicateScan && trial > 1 { #expect(session.reused > 0) }
            }
        }
        let session = ClutterSession()
        var cancelRequest = ClutterRequest(duplicateMinimumBytes: 4096, findDuplicates: true, ignore: .empty())
        cancelRequest.session = session
        let cancelled = Task<ContinuousClock.Instant?, Never> { [cancelRequest] in
            for await event in scanner.scan(cancelRequest) {
                if case .progress(let progress) = event, progress.filesSeen >= 10_000 {
                    session.setPaused(true)
                    try? await Task.sleep(for: .milliseconds(60))
                    let start = ContinuousClock.now
                    withUnsafeCurrentTask { $0?.cancel() }
                    return start
                }
            }
            return nil as ContinuousClock.Instant?
        }
        let started = try #require(await cancelled.value)
        defer { session.setPaused(false) }
        while !session.didFinish && started.duration(to: .now) < .seconds(2) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let elapsed = started.duration(to: .now)
        print("ClutterBench paused cancellation to worker exit \(elapsed)")
        #expect(session.didFinish && elapsed < .seconds(1))
    }
}
