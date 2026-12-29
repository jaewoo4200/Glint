import CoreBluetooth
import Foundation
@testable import GlintCore
import Testing

/// BluetoothDevicesService's pure mapping: registry properties, private getter answers and IOBluetooth's class of
/// device → ConnectedDevice. The values are the ones measured on the development Mac (docs/engine.md "연결된 기기").
@Suite struct BluetoothDevicesTests {
    typealias Service = BluetoothDevicesService

    /// The Magic Trackpad's AppleDeviceManagementHIDEventService (macOS 26.6.2): an empty Product, the battery.
    static var trackpadService: [String: Any] { [
        "Transport": "Bluetooth", "DeviceAddress": "3c-34-64-0b-75-50", "SerialNumber": "3C:34:64:0B:75:50",
        "Product": "", "BatteryPercent": NSNumber(value: 80), "PrimaryUsagePage": NSNumber(value: 65280),
        "PrimaryUsage": NSNumber(value: 11), "BluetoothDevice": true, "VendorID": NSNumber(value: 76),
    ] }

    /// The LT84's IOHIDUserDevice (BLE): a name, a keyboard usage, no battery.
    static var lt84Service: [String: Any] { [
        "Transport": "Bluetooth Low Energy", "DeviceAddress": "cf-c5-e8-4d-64-13", "Product": "LT84 BT5.1_1",
        "PrimaryUsagePage": NSNumber(value: 1), "PrimaryUsage": NSNumber(value: 6),
    ] }

    @Test func addresses() {
        #expect(Service.normalizedAddress("3C:34:64:0B:75:50") == "3c-34-64-0b-75-50")
        #expect(Service.normalizedAddress("3c-34-64-0b-75-50") == "3c-34-64-0b-75-50")
        #expect(Service.normalizedAddress("3c-34-64-0b-75") == nil)
        #expect(Service.normalizedAddress("GMTXJXG0H8TT") == nil)
        #expect(Service.normalizedAddress("") == nil)
    }

    @Test("registry: Bluetooth services with an address; an empty Product is no name")
    func registryEntries() throws {
        let trackpad = try #require(Service.registryEntry(from: Self.trackpadService))
        #expect(trackpad == .init(address: "3c-34-64-0b-75-50", product: nil, battery: 80, usagePage: 65280, usage: 11))
        let lt84 = try #require(Service.registryEntry(from: Self.lt84Service))
        #expect(lt84 == .init(address: "cf-c5-e8-4d-64-13", product: "LT84 BT5.1_1", battery: nil, usagePage: 1, usage: 6))
        // The serial number stands in for a missing DeviceAddress (Apple's HID user devices).
        var serialOnly = Self.trackpadService
        serialOnly["DeviceAddress"] = nil
        #expect(Service.registryEntry(from: serialOnly)?.address == "3c-34-64-0b-75-50")
        // The built-in keyboard and trackpad (FIFO transport), and services without an address, are not devices.
        #expect(Service.registryEntry(from: ["Transport": "FIFO", "Product": "Apple Internal Keyboard / Trackpad"]) == nil)
        #expect(Service.registryEntry(from: ["Transport": "Bluetooth", "Product": "x"]) == nil)
    }

    @Test("private getters: single, else combined, else the headset's, else the lower bud; 0 is not reported")
    func privateBattery() {
        #expect(Service.privateBattery([:]) == nil)
        #expect(Service.privateBattery(["batteryPercentSingle": 0, "batteryPercentCombined": 0, "headsetBattery": 0]) == nil)
        #expect(Service.privateBattery(["batteryPercentSingle": 64]) == 64)
        #expect(Service.privateBattery(["batteryPercentSingle": 0, "batteryPercentCombined": 55]) == 55)
        #expect(Service.privateBattery(["batteryPercentSingle": nil, "headsetBattery": 30]) == 30)
        #expect(Service.privateBattery(["batteryPercentLeft": 100, "batteryPercentRight": 90]) == 90)
        #expect(Service.privateBattery(["batteryPercentLeft": 0, "batteryPercentRight": 70]) == 70)
        #expect(Service.privateBattery(["batteryPercentSingle": 255]) == nil)
    }

    @Test("kinds: the name first, then the class of device")
    func kinds() {
        #expect(Service.kind(name: "Jaewoo’s Magic Trackpad C", classMajor: 0x05, classMinor: 0x20) == .trackpad)
        #expect(Service.kind(name: "Magic Mouse", classMajor: 0x05, classMinor: 0x20) == .mouse)
        #expect(Service.kind(name: "Keyboard K380", classMajor: 0x05, classMinor: 0x10) == .keyboard)
        #expect(Service.kind(name: "Jaewoo’s AirPods Pro", classMajor: 0x04, classMinor: 0x06) == .headphones)
        #expect(Service.kind(name: "Jaewoo’s Apple Watch", classMajor: 0x07, classMinor: 0x01) == .watch)
        #expect(Service.kind(name: "Jaewoo’s iPhone", classMajor: 0x02, classMinor: 0x03) == .phone)
        #expect(Service.kind(name: "SM-M1300Q", classMajor: 0x05, classMinor: 0x20) == .mouse)
        #expect(Service.kind(name: "AULA-F87Pro 5.0", classMajor: 0x05, classMinor: 0x10) == .keyboard)
        #expect(Service.kind(name: "Combo", classMajor: 0x05, classMinor: 0x30) == .keyboard)
        #expect(Service.kind(name: "LT84", classMajor: 0x04, classMinor: 0x01) == .headphones)
        #expect(Service.kind(name: "Boom", classMajor: 0x04, classMinor: 0x05) == .speaker)
        #expect(Service.kind(name: "Galaxy", classMajor: 0x02, classMinor: 0x0C) == .phone)
        #expect(Service.kind(name: "Jaewoo’s MacBook Air", classMajor: 0x01, classMinor: 0x03) == .other)
        let lt84 = Service.RegistryEntry(address: "cf-c5-e8-4d-64-13", product: "LT84 BT5.1_1", battery: nil, usagePage: 1, usage: 6)
        #expect(Service.kind(registry: lt84) == .keyboard)
        #expect(Service.kind(registry: .init(address: "a", product: "Pointer", battery: nil, usagePage: 1, usage: 2)) == .mouse)
        #expect(Service.kind(registry: .init(address: "a", product: nil, battery: nil, usagePage: 65280, usage: 11)) == .other)
    }

    @Test("merge: the private battery, else the registry's; registry-only devices join; connected first, then by name")
    func merge() {
        let paired = [
            Service.Paired(address: "fc-b6-d8-cb-7b-08", name: "Jaewoo’s AirPods", isConnected: false, classMajor: 0x04,
                           classMinor: 0x06, battery: nil),
            Service.Paired(address: "3C:34:64:0B:75:50", name: "Jaewoo’s Magic Trackpad C", isConnected: true, classMajor: 0x05,
                           classMinor: 0x20, battery: nil),
            Service.Paired(address: "14-28-76-b8-ec-f4", name: "Jaewoo’s AirPods Pro", isConnected: true, classMajor: 0x04,
                           classMinor: 0x06, battery: 100),
        ]
        let registry = [Service.registryEntry(from: Self.trackpadService)!, Service.registryEntry(from: Self.lt84Service)!,
                        Service.RegistryEntry(address: "cf-c5-e8-4d-64-13", product: "LT84 BT5.1_1", battery: nil, usagePage: 1, usage: 6)]
        let devices = Service.merge(paired: paired, registry: registry)
        #expect(devices == [
            ConnectedDevice(id: "14-28-76-b8-ec-f4", name: "Jaewoo’s AirPods Pro", kind: .headphones, batteryPercent: 100, isConnected: true),
            ConnectedDevice(id: "3c-34-64-0b-75-50", name: "Jaewoo’s Magic Trackpad C", kind: .trackpad, batteryPercent: 80, isConnected: true),
            ConnectedDevice(id: "cf-c5-e8-4d-64-13", name: "LT84 BT5.1_1", kind: .keyboard, batteryPercent: nil, isConnected: true),
            ConnectedDevice(id: "fc-b6-d8-cb-7b-08", name: "Jaewoo’s AirPods", kind: .headphones, batteryPercent: nil, isConnected: false),
        ])
        // Without the Bluetooth permission only the registry speaks: a nameless service is left out.
        #expect(Service.merge(paired: [], registry: registry).map(\.name) == ["LT84 BT5.1_1"])
    }

    @Test("IOBluetooth is read when allowed or not yet asked, never when denied")
    func permission() {
        #expect(Service.mayReadPaired(.allowedAlways))
        #expect(Service.mayReadPaired(.notDetermined))
        #expect(!Service.mayReadPaired(.denied))
        #expect(!Service.mayReadPaired(.restricted))
    }
}
