@testable import GlintCore
import Testing

@Suite struct ProcessMonitorTimebaseTests {
    @Test func appleSiliconCountersProduceOneBusyCore() throws {
        // 24 million Mach ticks are one second at 125/3 ns per tick, split across user and kernel time.
        let ns = try #require(ProcessMonitorService.cpuNanoseconds(userTicks: 18_000_000, systemTicks: 6_000_000,
                                                                  numerator: 125, denominator: 3))
        #expect(ns == 1_000_000_000)
        let first = ProcessRules.Reading(pid: 7, cpuNanoseconds: 0, memoryBytes: 1, ownerUID: 501)
        let second = ProcessRules.Reading(pid: 7, cpuNanoseconds: ns, memoryBytes: 1, ownerUID: 501)
        #expect(ProcessRules.cpuCores(first: first, second: second, interval: .seconds(1)) == 1)
    }

    @Test func unityTimebasePreservesIntelCounters() {
        #expect(ProcessMonitorService.cpuNanoseconds(userTicks: 750_000_000, systemTicks: 250_000_000,
                                                     numerator: 1, denominator: 1) == 1_000_000_000)
    }

    @Test func largeCountersDoNotOverflowBeforeDivision() {
        let large: UInt64 = 1_000_000_000_000_000_000
        #expect(ProcessMonitorService.cpuNanoseconds(userTicks: large, systemTicks: large,
                                                     numerator: 125, denominator: 125) == 2 * large)
        #expect(ProcessMonitorService.cpuNanoseconds(userTicks: .max, systemTicks: .max,
                                                     numerator: 125, denominator: 3) == .max)
        #expect(ProcessMonitorService.cpuNanoseconds(userTicks: 2, systemTicks: 1,
                                                     numerator: 125, denominator: 3) == 125)
    }

    @Test func invalidTimebaseDoesNotInventAReading() {
        #expect(ProcessMonitorService.cpuNanoseconds(userTicks: 1, systemTicks: 1, numerator: 1, denominator: 0) == nil)
        #expect(ProcessMonitorService.cpuNanoseconds(userTicks: 1, systemTicks: 1, numerator: 0, denominator: 1) == nil)
    }
}
