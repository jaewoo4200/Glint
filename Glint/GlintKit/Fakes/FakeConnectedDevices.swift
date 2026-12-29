// GlintFakes · FakeConnectedDevices: the world's paired Bluetooth devices, as they are (tests and captures set them
// through FakeWorld.setConnectedDevices). No radio, no registry.
//
// Public API:
//   FakeConnectedDevices(world:)    ConnectedDevicesProviding over the world's `connectedDevices`
//   ConnectedDevice.samples         the sample Mac's devices (Magic Mouse 81 %, Magic Keyboard 100 %, LT84 헤드셋 without
//                                   a battery reading)
import Foundation
import GlintCore

public struct FakeConnectedDevices: ConnectedDevicesProviding {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func devices() async -> [ConnectedDevice] {
        world.connectedDevices
    }
}

extension ConnectedDevice {
    /// Three connected devices: a mouse and a keyboard that report their battery, a headset that does not.
    public static let samples: [ConnectedDevice] = [
        ConnectedDevice(id: "3c-34-64-0b-75-51", name: "Magic Keyboard", kind: .keyboard, batteryPercent: 100, isConnected: true),
        ConnectedDevice(id: "3c-34-64-0b-75-50", name: "Magic Mouse", kind: .mouse, batteryPercent: 81, isConnected: true),
        ConnectedDevice(id: "cf-c5-e8-4d-64-13", name: "LT84 헤드셋", kind: .headphones, batteryPercent: nil, isConnected: true),
    ]
}
