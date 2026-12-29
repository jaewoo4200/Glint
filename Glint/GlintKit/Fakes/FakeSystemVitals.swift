// GlintFakes · FakeSystemVitals: the world's vitals, as they are (tests and captures set them through
// FakeWorld.setVitals). `sampledAt` is the world's clock. No hardware, no monitor.
//
// Public API:
//   FakeSystemVitals(world:)        SystemVitalsProviding over the world's `vitals`
//   SystemVitals.sample(now:)       the sample Mac's vitals (64 GB at 47 %, CPU 26 % cool, battery full, Wi-Fi)
import Foundation
import GlintCore

public struct FakeSystemVitals: SystemVitalsProviding {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func sample() async -> SystemVitals {
        var vitals = world.vitals
        vitals.sampledAt = world.now
        return vitals
    }
}

extension SystemVitals {
    /// The sample Mac of the fake world: 64 GB with 47 % in use under normal pressure, a quarter of the CPU busy and
    /// cool, a full battery on the charger, Wi-Fi.
    public static func sample(now: Date) -> SystemVitals {
        SystemVitals(memory: Memory(totalBytes: 68_719_476_736, usedBytes: 32_298_154_066, pressure: .normal),
                     cpu: CPU(load: 0.26, thermal: .nominal),
                     battery: Battery(percent: 100, state: .charged),
                     network: .connected(.wifi),
                     sampledAt: now)
    }
}
