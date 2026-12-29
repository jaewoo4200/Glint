import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite struct FakeConnectedDevicesTests {
    @Test func reportsTheWorldsDevices() async {
        let world = FakeWorld()
        let services = Services.fake(world: world)
        let first = await services.connectedDevices.devices()
        #expect(first == ConnectedDevice.samples)
        #expect(first.map(\.name) == ["Magic Keyboard", "Magic Mouse", "LT84 헤드셋"])
        #expect(first.map(\.batteryPercent) == [100, 81, nil])
        #expect(first.filter { !$0.isConnected }.isEmpty)

        let low = [ConnectedDevice(id: "aa-bb-cc-dd-ee-ff", name: "Magic Mouse", kind: .mouse, batteryPercent: 7, isConnected: true)]
        world.setConnectedDevices(low)
        #expect(await services.connectedDevices.devices() == low)
        world.setConnectedDevices([])
        #expect(await services.connectedDevices.devices().isEmpty)
    }

    @Test func batteryIsClampedToAPercent() {
        #expect(ConnectedDevice(id: "x", name: "x", kind: .other, batteryPercent: 140, isConnected: true).batteryPercent == 100)
        #expect(ConnectedDevice(id: "x", name: "x", kind: .other, batteryPercent: -3, isConnected: true).batteryPercent == 0)
    }
}
