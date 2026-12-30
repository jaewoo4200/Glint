// GlintCore model · SystemVitals: what the menu bar window says about the Mac right now (memory, CPU, battery,
// network). Read on demand, never persisted; nothing here changes the Mac. The numbers are the same ones the
// system shows (Activity Monitor's memory pressure level, the battery menu's percent), so the window never
// contradicts the Mac.
import Foundation

public struct SystemVitals: Sendable, Equatable {
    public struct Rates: Sendable, Equatable {
        public let received, sent: Int64
    }
    public var rates: Rates?
    public var diskFraction: Double?
    /// The kernel's memory pressure level (kern.memorystatus_vm_pressure_level): 1 normal, 2 warning, 4 critical.
    public enum MemoryPressure: Sendable, Equatable {
        case normal, warning, critical
    }

    public struct Memory: Sendable, Equatable {
        public var totalBytes: ByteCount
        /// Active + wired + compressed pages: what the Mac cannot drop without swapping ("app memory" + wired).
        public var usedBytes: ByteCount
        public var pressure: MemoryPressure

        public init(totalBytes: ByteCount, usedBytes: ByteCount, pressure: MemoryPressure) {
            self.totalBytes = totalBytes
            self.usedBytes = usedBytes
            self.pressure = pressure
        }

        /// 0...1 of the physical memory in use.
        public var usedFraction: Double { totalBytes > 0 ? min(max(Double(usedBytes) / Double(totalBytes), 0), 1) : 0 }
    }

    /// ProcessInfo.thermalState, in Glint's words (the Mac exposes no public die temperature; the state is what
    /// macOS itself acts on).
    public enum Thermal: Sendable, Equatable {
        case nominal, fair, serious, critical
    }

    public struct CPU: Sendable, Equatable {
        /// Busy share of every core over the last sample interval, 0...1; nil until a second reading exists (the
        /// load is a delta of kernel tick counters).
        public var load: Double?
        public var thermal: Thermal

        public init(load: Double?, thermal: Thermal) {
            self.load = load
            self.thermal = thermal
        }
    }

    public enum BatteryState: Sendable, Equatable {
        /// Plugged in and filling.
        case charging
        /// Plugged in, at its charge limit (100 %, or the optimised limit).
        case charged
        /// Running on the battery.
        case discharging
        /// Plugged in but not charging (held below the limit, or the adapter is too weak).
        case acPower
    }

    public struct Battery: Sendable, Equatable {
        /// 0...100, the same number the battery menu shows.
        public var percent: Int
        public var state: BatteryState
        public var health: String?

        public init(percent: Int, state: BatteryState) {
            self.percent = min(max(percent, 0), 100)
            self.state = state
        }
    }

    public enum NetworkInterface: Sendable, Equatable {
        case wifi, wired, cellular, other
    }

    public enum Network: Sendable, Equatable {
        case connected(NetworkInterface)
        case disconnected
    }

    public var memory: Memory
    public var cpu: CPU
    /// nil on a Mac without a battery (a desktop).
    public var battery: Battery?
    public var network: Network
    public var sampledAt: Date

    public init(memory: Memory, cpu: CPU, battery: Battery?, network: Network, sampledAt: Date) {
        self.memory = memory
        self.cpu = cpu
        self.battery = battery
        self.network = network
        self.sampledAt = sampledAt
    }
}

/// Reads the vitals. One reading per call; the CPU load is a delta against the previous call, so the first reading
/// of a provider has no load (callers sample twice, a second apart, before showing one).
public protocol SystemVitalsProviding: Sendable {
    func sample() async -> SystemVitals
}
