import Foundation
@testable import GlintCore
import IOKit.ps
import Testing

@Suite struct SystemVitalsTests {
    @Test func memoryAddsActiveWiredAndCompressedPagesAndMapsThePressureLevel() {
        let page: UInt64 = 16_384
        let m = SystemVitalsService.memory(totalBytes: 1_000 * page, activePages: 300, wiredPages: 100, compressedPages: 50,
                                           pageSize: page, pressureLevel: 1)
        #expect(m.totalBytes == ByteCount(1_000 * page))
        #expect(m.usedBytes == ByteCount(450 * page))
        #expect(m.pressure == .normal)
        #expect(abs(m.usedFraction - 0.45) < 0.0001)
        #expect(SystemVitalsService.memory(totalBytes: 10, activePages: 0, wiredPages: 0, compressedPages: 0, pageSize: 1, pressureLevel: 2).pressure == .warning)
        #expect(SystemVitalsService.memory(totalBytes: 10, activePages: 0, wiredPages: 0, compressedPages: 0, pageSize: 1, pressureLevel: 4).pressure == .critical)
        #expect(SystemVitalsService.memory(totalBytes: 10, activePages: 0, wiredPages: 0, compressedPages: 0, pageSize: 1, pressureLevel: 0).pressure == .normal)
    }

    @Test func memoryNeverExceedsThePhysicalTotal() {
        let m = SystemVitalsService.memory(totalBytes: 100, activePages: 80, wiredPages: 80, compressedPages: 0, pageSize: 1, pressureLevel: 1)
        #expect(m.usedBytes == 100)
        #expect(m.usedFraction == 1)
    }

    @Test func cpuLoadIsTheBusyShareOfTheTickDelta() {
        let a = SystemVitalsService.CPUTicks(busy: 1_000, total: 4_000)
        let b = SystemVitalsService.CPUTicks(busy: 1_250, total: 5_000)
        #expect(SystemVitalsService.load(previous: a, current: b) == 0.25)
        // No movement, or counters that went backwards (a reboot): no load.
        #expect(SystemVitalsService.load(previous: a, current: a) == nil)
        #expect(SystemVitalsService.load(previous: b, current: a) == nil)
    }

    @Test func liveServiceSamplesTwiceAndReportsALoadOnTheSecondReading() async {
        let service = SystemVitalsService()
        let first = await service.sample()
        #expect(first.cpu.load == nil)
        #expect(first.memory.totalBytes > 0)
        #expect(first.memory.usedBytes <= first.memory.totalBytes)
        try? await Task.sleep(for: .milliseconds(150))
        let second = await service.sample()
        if let load = second.cpu.load {
            #expect(load >= 0 && load <= 1)
        }
        #expect(second.sampledAt >= first.sampledAt)
    }

    @Test func thermalStatesMapOneToOne() {
        #expect(SystemVitalsService.thermal(.nominal) == .nominal)
        #expect(SystemVitalsService.thermal(.fair) == .fair)
        #expect(SystemVitalsService.thermal(.serious) == .serious)
        #expect(SystemVitalsService.thermal(.critical) == .critical)
    }

    @Test func batteryReadsTheInternalBatteryDescription() {
        func description(current: Int, max: Int = 100, ac: Bool, charging: Bool, charged: Bool = false,
                         type: String = kIOPSInternalBatteryType) -> [String: Any] {
            [kIOPSTypeKey: type, kIOPSCurrentCapacityKey: current, kIOPSMaxCapacityKey: max,
             kIOPSPowerSourceStateKey: ac ? kIOPSACPowerValue : kIOPSBatteryPowerValue,
             kIOPSIsChargingKey: charging, kIOPSIsChargedKey: charged]
        }
        #expect(SystemVitalsService.battery(from: description(current: 62, ac: true, charging: true)) == .init(percent: 62, state: .charging))
        #expect(SystemVitalsService.battery(from: description(current: 100, ac: true, charging: false, charged: true)) == .init(percent: 100, state: .charged))
        #expect(SystemVitalsService.battery(from: description(current: 80, ac: true, charging: false)) == .init(percent: 80, state: .acPower))
        #expect(SystemVitalsService.battery(from: description(current: 43, ac: false, charging: false)) == .init(percent: 43, state: .discharging))
        // Capacities in mAh: the percent is the ratio.
        #expect(SystemVitalsService.battery(from: description(current: 2_500, max: 5_000, ac: false, charging: false))?.percent == 50)
        // A UPS or an external source is not the Mac's battery.
        #expect(SystemVitalsService.battery(from: description(current: 50, ac: true, charging: false, type: "UPS")) == nil)
    }

    @Test func networkPrefersWiredOverWifiAndReportsDisconnected() {
        #expect(SystemVitalsService.network(satisfied: true, wifi: true, wired: true, cellular: false) == .connected(.wired))
        #expect(SystemVitalsService.network(satisfied: true, wifi: true, wired: false, cellular: false) == .connected(.wifi))
        #expect(SystemVitalsService.network(satisfied: true, wifi: false, wired: false, cellular: true) == .connected(.cellular))
        #expect(SystemVitalsService.network(satisfied: true, wifi: false, wired: false, cellular: false) == .connected(.other))
        #expect(SystemVitalsService.network(satisfied: false, wifi: true, wired: false, cellular: false) == .disconnected)
    }
}
