import Foundation
import GlintCore
@testable import GlintFeatures
import Testing

/// The pure rules behind 성능 › 무거운 프로세스: the heavy filter's thresholds, who can be checked, how checked rows
/// become a plan against a fresh scan, what a quit's outcome means for the report, and the CPU column's text.
@Suite struct PerformanceProcessRulesTests {
    private func load(_ pid: Int32, _ name: String, cpu: Double = 0, memory: ByteCount = 0, bundle: String? = nil,
                      protection: ProcessProtection? = nil) -> ProcessLoad {
        ProcessLoad(pid: pid, name: name, bundleID: bundle.map { "com.example.\($0)" },
                    bundleURL: bundle.map { URL(filePath: "/Applications/\($0).app") },
                    executablePath: "/usr/local/bin/\(name)", cpuCores: cpu, memoryBytes: memory, ownerUID: 501,
                    protection: protection)
    }

    private func scan(_ loads: [ProcessLoad]) -> ProcessScan {
        ProcessScan(processes: loads, interval: .seconds(2), coreCount: 10, sampledAt: Date(timeIntervalSince1970: 0))
    }

    @Test func heavyKeepsEitherThresholdAndTheScansOrder() {
        let rows = [
            load(1, "busy", cpu: 0.25),
            load(2, "almost", cpu: 0.249, memory: 999_999_999),
            load(3, "big", memory: 1_000_000_000),
            load(4, "daemon", cpu: 0.9, protection: .system),
            load(5, "idle"),
        ]
        #expect(PerformanceProcessRules.heavy(scan(rows)).map(\.pid) == [1, 3, 4])
        // Decimal GB, the unit the rows are written in: 1.06 GB is listed even though it is under one GiB.
        #expect(PerformanceProcessRules.heavy(scan([load(6, "slack", memory: 1_060_000_000)])).count == 1)
        #expect(PerformanceProcessRules.heavy(scan(rows), minimumCPU: 0.5, minimumMemory: 2_000_000_000).map(\.pid) == [4])
    }

    @Test func onlyUnprotectedRowsCanBeChosen() {
        #expect(PerformanceProcessRules.canSelect(load(1, "node")))
        #expect(!PerformanceProcessRules.canSelect(load(2, "WindowServer", protection: .system)))
        #expect(!PerformanceProcessRules.canSelect(load(3, "Glint", bundle: "Glint", protection: .glint)))
    }

    @Test func planSplitsDedupesAndRefuses() {
        let chrome = load(10, "Chrome", bundle: "Chrome")
        let chromeTwo = load(11, "Chrome", bundle: "Chrome")
        let node = load(20, "node")
        let gone = load(30, "gone")
        let reused = load(40, "worker")
        let locked = load(50, "launchd", protection: .system)
        var renamed = reused
        renamed.name = "other"
        renamed.executablePath = "/usr/bin/other"
        let current = scan([chrome, chromeTwo, node, renamed, locked])
        let plan = PerformanceProcessRules.plan(chosen: [chrome, chromeTwo, node, gone, reused, locked], current: current)
        #expect(plan.apps.map(\.pid) == [10])                    // one quit per bundle
        #expect(plan.helpers.map(\.pid) == [20])
        #expect(plan.refused.map(\.pid) == [30, 40, 50])         // ended, pid reused, protected
        #expect(plan.stepCount == 2 && !plan.isEmpty)
        #expect(PerformanceProcessRules.plan(chosen: [gone], current: current).isEmpty)
    }

    @Test func quitOutcomesMapToTheReport() {
        typealias Rules = PerformanceProcessRules
        #expect(Rules.outcome(quit: .quit, forced: nil) == .quit)
        #expect(Rules.outcome(quit: .notRunning, forced: nil) == .vanished)
        #expect(Rules.outcome(quit: .refused, forced: nil) == .refused)
        #expect(Rules.outcome(quit: .timedOut, forced: nil) == .timedOut)
        #expect(Rules.outcome(quit: .timedOut, forced: .quit) == .forceQuit)
        #expect(Rules.outcome(quit: .timedOut, forced: .notRunning) == .forceQuit)
        #expect(Rules.outcome(quit: .timedOut, forced: .refused) == .timedOut)
        #expect(PerformanceStore.ProcessOutcome.signalled.isDone && !PerformanceStore.ProcessOutcome.vanished.isDone)
    }

    @Test func cpuReadsLikeActivityMonitor() {
        #expect(PerformanceProcessRules.cpuText(1.42) == "142 %")
        #expect(PerformanceProcessRules.cpuText(3.8) == "380 %")
        #expect(PerformanceProcessRules.cpuText(0.004) == "0 %")
        #expect(PerformanceProcessRules.cpuText(12.5) == "1,250 %")
    }
}
