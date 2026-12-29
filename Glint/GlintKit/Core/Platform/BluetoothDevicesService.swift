// GlintCore platform · BluetoothDevicesService: the live ConnectedDevicesProviding. Names, connection state and
// the device class come from IOBluetooth (`IOBluetoothDevice.pairedDevices()`, which needs the Bluetooth permission:
// NSBluetoothAlwaysUsageDescription); batteries come from IOBluetooth's private per-device battery getters
// (`batteryPercentSingle` …, each guarded by `responds(to:)`; absent → nil) and, failing those, from the IORegistry's
// `BatteryPercent` key on the HID services the accessory drivers publish (docs/engine.md "연결된 기기" lists what
// works for which device on the measured Mac). Bluetooth HID devices the registry shows but IOBluetooth does not
// (BLE keyboards; every device when the permission is denied) are added from the registry. Read-only: nothing here
// talks to a device. Every mapping is a pure static function so it is tested without the hardware.
import CoreBluetooth
import Foundation
import IOBluetooth
import IOKit

public actor BluetoothDevicesService: ConnectedDevicesProviding {
    /// One paired device as IOBluetooth describes it, before the model.
    public struct Paired: Sendable, Equatable {
        public var address: String
        public var name: String
        public var isConnected: Bool
        public var classMajor: UInt32
        public var classMinor: UInt32
        /// From the private getters (`privateBattery`); nil when none answers.
        public var battery: Int?

        public init(address: String, name: String, isConnected: Bool, classMajor: UInt32, classMinor: UInt32, battery: Int?) {
            self.address = address
            self.name = name
            self.isConnected = isConnected
            self.classMajor = classMajor
            self.classMinor = classMinor
            self.battery = battery
        }
    }

    /// One Bluetooth HID service of the IORegistry, before the model.
    public struct RegistryEntry: Sendable, Equatable {
        public var address: String
        public var product: String?
        public var battery: Int?
        public var usagePage: Int?
        public var usage: Int?

        public init(address: String, product: String?, battery: Int?, usagePage: Int?, usage: Int?) {
            self.address = address
            self.product = product
            self.battery = battery
            self.usagePage = usagePage
            self.usage = usage
        }
    }

    /// The registry classes read for HID batteries and BLE devices: Apple's accessory event services (Magic Mouse,
    /// Keyboard, Trackpad), the classic and Apple HID drivers older macOS versions publish, and the user-space HID
    /// devices bluetoothd creates (BLE keyboards and mice).
    public static let registryClasses = ["AppleDeviceManagementHIDEventService", "IOBluetoothHIDDriver",
                                         "AppleHSBluetoothDevice", "IOHIDUserDevice"]

    /// IOBluetooth's private battery getters, in the order tried (all return 0 for "not reported").
    public static let privateBatterySelectors = ["batteryPercentSingle", "batteryPercentCombined", "headsetBattery",
                                                 "batteryPercentLeft", "batteryPercentRight"]

    /// IOBluetooth blocks while macOS shows the Bluetooth permission prompt: never on the cooperative pool.
    private let queue = DispatchQueue(label: "glint.bluetooth.devices", qos: .utility)

    public init() {}

    public func devices() async -> [ConnectedDevice] {
        await withCheckedContinuation { continuation in
            queue.async {
                let registry = Self.readRegistry()
                let paired = Self.mayReadPaired(CBManager.authorization) ? Self.readPaired() : []
                continuation.resume(returning: Self.merge(paired: paired, registry: registry))
            }
        }
    }

    // MARK: Pure mapping

    /// "3C:34:64:0B:75:50", "3c-34-64-0b-75-50" → "3c-34-64-0b-75-50"; nil unless six hex pairs.
    public static func normalizedAddress(_ raw: String) -> String? {
        let parts = raw.lowercased().split(whereSeparator: { $0 == ":" || $0 == "-" })
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        return parts.joined(separator: "-")
    }

    /// The Bluetooth permission allows IOBluetooth (or has not been asked yet: the first reading asks).
    public static func mayReadPaired(_ authorization: CBManagerAuthorization) -> Bool {
        switch authorization {
        case .allowedAlways, .notDetermined: true
        case .denied, .restricted: false
        @unknown default: false
        }
    }

    /// The private getters' answers (`nil` = the selector does not exist) → one percent: a single battery, else the
    /// combined one, else the headset's, else the lower bud of a pair. 0 means "not reported".
    public static func privateBattery(_ values: [String: Int?]) -> Int? {
        func valid(_ key: String) -> Int? {
            guard let value = values[key] ?? nil, (1...100).contains(value) else { return nil }
            return value
        }
        if let single = valid("batteryPercentSingle") { return single }
        if let combined = valid("batteryPercentCombined") { return combined }
        if let headset = valid("headsetBattery") { return headset }
        let buds = [valid("batteryPercentLeft"), valid("batteryPercentRight")].compactMap { $0 }
        return buds.min()
    }

    /// One registry service's properties → an entry; nil unless it is a Bluetooth device with an address.
    public static func registryEntry(from properties: [String: Any]) -> RegistryEntry? {
        let transport = properties["Transport"] as? String ?? ""
        guard transport.hasPrefix("Bluetooth") || (properties["BluetoothDevice"] as? Bool) == true else { return nil }
        let raw = (properties["DeviceAddress"] as? String) ?? (properties["SerialNumber"] as? String) ?? ""
        guard let address = normalizedAddress(raw) else { return nil }
        let product = (properties["Product"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let battery = (properties["BatteryPercent"] as? NSNumber)?.intValue
        return RegistryEntry(address: address, product: product, battery: battery,
                             usagePage: (properties["PrimaryUsagePage"] as? NSNumber)?.intValue,
                             usage: (properties["PrimaryUsage"] as? NSNumber)?.intValue)
    }

    /// The kind from the name first (Apple's accessories all report "peripheral · pointing" or "keyboard"), then the
    /// Bluetooth class of device (major: 1 computer, 2 phone, 4 audio, 5 peripheral, 7 wearable).
    public static func kind(name: String, classMajor: UInt32, classMinor: UInt32) -> ConnectedDevice.Kind {
        let lower = name.lowercased()
        if lower.contains("trackpad") { return .trackpad }
        if lower.contains("mouse") { return .mouse }
        if lower.contains("keyboard") { return .keyboard }
        if lower.contains("airpods") || lower.contains("beats") || lower.contains("headphone") || lower.contains("headset") || lower.contains("buds") {
            return .headphones
        }
        if lower.contains("watch") { return .watch }
        if lower.contains("iphone") { return .phone }
        switch classMajor {
        case 0x02: return .phone
        case 0x04:
            // Audio minor: 0x05 loudspeaker; headset, hands-free, headphones and the rest are worn.
            return classMinor == 0x05 ? .speaker : .headphones
        case 0x05:
            // Peripheral minor, upper bits: 0x10 keyboard, 0x20 pointing, 0x30 combo.
            switch classMinor & 0x30 {
            case 0x10, 0x30: return .keyboard
            case 0x20: return .mouse
            default: return .other
            }
        case 0x07: return .watch
        default: return .other
        }
    }

    /// The kind of a registry-only device from its HID usage (page 1: 2 mouse, 6 keyboard).
    public static func kind(registry entry: RegistryEntry) -> ConnectedDevice.Kind {
        if let product = entry.product {
            let byName = kind(name: product, classMajor: 0, classMinor: 0)
            if byName != .other { return byName }
        }
        guard entry.usagePage == 1 else { return .other }
        switch entry.usage {
        case 2: return .mouse
        case 6: return .keyboard
        default: return .other
        }
    }

    /// The paired devices with their batteries (private getter, else the registry's), plus registry devices
    /// IOBluetooth did not list (connected, by definition: the registry only holds live services). Connected first,
    /// then by name.
    public static func merge(paired: [Paired], registry: [RegistryEntry]) -> [ConnectedDevice] {
        var byAddress: [String: RegistryEntry] = [:]
        for entry in registry {
            var merged = byAddress[entry.address] ?? entry
            merged.product = merged.product ?? entry.product
            merged.battery = merged.battery ?? entry.battery
            if merged.usagePage != 1, entry.usagePage == 1 {
                merged.usagePage = entry.usagePage
                merged.usage = entry.usage
            }
            byAddress[entry.address] = merged
        }
        var devices: [ConnectedDevice] = []
        var seen = Set<String>()
        for device in paired {
            guard let address = normalizedAddress(device.address), seen.insert(address).inserted else { continue }
            let entry = byAddress[address]
            devices.append(ConnectedDevice(id: address, name: device.name,
                                           kind: kind(name: device.name, classMajor: device.classMajor, classMinor: device.classMinor),
                                           batteryPercent: device.battery ?? entry?.battery,
                                           isConnected: device.isConnected || entry != nil))
        }
        for (address, entry) in byAddress where !seen.contains(address) {
            guard let product = entry.product else { continue }
            devices.append(ConnectedDevice(id: address, name: product, kind: kind(registry: entry),
                                           batteryPercent: entry.battery, isConnected: true))
        }
        return devices.sorted {
            if $0.isConnected != $1.isConnected { return $0.isConnected }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    // MARK: Reading

    static func readPaired() -> [Paired] {
        guard let list = IOBluetoothDevice.pairedDevices() else { return [] }
        return list.compactMap { item -> Paired? in
            guard let device = item as? IOBluetoothDevice, let address = device.addressString else { return nil }
            var values: [String: Int?] = [:]
            for key in privateBatterySelectors where device.responds(to: NSSelectorFromString(key)) {
                values[key] = (device.value(forKey: key) as? NSNumber)?.intValue
            }
            return Paired(address: address, name: device.name ?? device.nameOrAddress ?? address,
                          isConnected: device.isConnected(), classMajor: device.deviceClassMajor,
                          classMinor: device.deviceClassMinor, battery: privateBattery(values))
        }
    }

    static func readRegistry() -> [RegistryEntry] {
        var entries: [RegistryEntry] = []
        for name in registryClasses {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            var service = IOIteratorNext(iterator)
            while service != 0 {
                var unmanaged: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                   let properties = unmanaged?.takeRetainedValue() as? [String: Any],
                   let entry = registryEntry(from: properties) {
                    entries.append(entry)
                }
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
        }
        return entries
    }
}
