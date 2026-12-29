import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite struct FakeSystemVitalsTests {
    @Test func reportsTheWorldsVitalsOnTheWorldsClock() async {
        let world = FakeWorld()
        let services = Services.fake(world: world)
        let first = await services.vitals.sample()
        #expect(first == SystemVitals.sample(now: world.now))
        #expect(first.memory.pressure == .normal)
        #expect(first.battery?.state == .charged)
        #expect(first.network == .connected(.wifi))

        world.advance(by: .seconds(30))
        var hot = SystemVitals.sample(now: world.now)
        hot.memory.pressure = .critical
        hot.cpu = .init(load: 0.91, thermal: .serious)
        hot.battery = .init(percent: 12, state: .discharging)
        hot.network = .disconnected
        world.setVitals(hot)
        let second = await services.vitals.sample()
        #expect(second == hot)
        #expect(second.sampledAt == world.now)
    }
}
