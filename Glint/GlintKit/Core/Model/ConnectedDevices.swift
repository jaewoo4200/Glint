// GlintCore model · ConnectedDevices: the Bluetooth accessories paired with this Mac (mouse, keyboard, trackpad,
// headphones…) and their battery, for the menu bar window's "연결된 기기" well. Read on demand, never persisted;
// nothing here changes the Mac or any device.
import Foundation

public struct ConnectedDevice: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable, CaseIterable {
        case mouse, keyboard, trackpad, headphones, speaker, watch, phone, other
    }

    /// The device's Bluetooth address, lower case with dashes ("3c-34-64-0b-75-50"): stable across readings.
    public var id: String
    public var name: String
    public var kind: Kind
    /// 0...100 as the device reports it; nil when it reports none (or Glint cannot read it).
    public var batteryPercent: Int?
    public var isConnected: Bool

    public init(id: String, name: String, kind: Kind, batteryPercent: Int?, isConnected: Bool) {
        self.id = id
        self.name = name
        self.kind = kind
        self.batteryPercent = batteryPercent.map { min(max($0, 0), 100) }
        self.isConnected = isConnected
    }
}

/// Reads the paired devices. One reading per call; connected devices first, then by name.
public protocol ConnectedDevicesProviding: Sendable {
    func devices() async -> [ConnectedDevice]
}
