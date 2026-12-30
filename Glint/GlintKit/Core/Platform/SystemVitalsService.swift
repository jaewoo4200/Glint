// GlintCore platform · SystemVitalsService: the live SystemVitalsProviding. Memory from host_statistics64 and the
// kernel's pressure level, CPU from host_processor_info tick deltas, the thermal state from ProcessInfo, the
// battery from IOKit's power sources, the network from an NWPathMonitor kept running for the service's lifetime.
// Every mapping from raw numbers to the model is a pure static function so it can be tested without the hardware.
import Darwin
import Foundation
import IOKit.ps
import Network
import Synchronization

public actor SystemVitalsService: SystemVitalsProviding {
    /// Kernel tick counters summed over every core.
    public struct CPUTicks: Sendable, Equatable {
        public var busy: UInt64
        public var total: UInt64

        public init(busy: UInt64, total: UInt64) {
            self.busy = busy
            self.total = total
        }
    }

    /// The latest path, as the model's enum (NWPath itself stays on the monitor's queue).
    private final class NetworkBox: Sendable {
        let state = Mutex<SystemVitals.Network>(.disconnected)
    }

    private var traffic: InterfaceSample?
    private var previousTicks: CPUTicks?
    private let monitor = NWPathMonitor()
    private let network = NetworkBox()

    public init() {
        let box = network
        monitor.pathUpdateHandler = { path in
            box.state.withLock { $0 = Self.network(satisfied: path.status == .satisfied,
                                                   wifi: path.usesInterfaceType(.wifi),
                                                   wired: path.usesInterfaceType(.wiredEthernet),
                                                   cellular: path.usesInterfaceType(.cellular)) }
        }
        monitor.start(queue: DispatchQueue(label: "glint.vitals.network", qos: .utility))
    }

    deinit {
        monitor.cancel()
    }

    public func sample() async -> SystemVitals {
        let ticks = Self.readCPUTicks()
        let load: Double? = if let previous = previousTicks, let ticks { Self.load(previous: previous, current: ticks) } else { nil }
        if let ticks { previousTicks = ticks }
        var result = SystemVitals(memory: Self.readMemory(),
                            cpu: SystemVitals.CPU(load: load, thermal: Self.thermal(ProcessInfo.processInfo.thermalState)),
                            battery: Self.readBattery(),
                            network: network.state.withLock { $0 },
                            sampledAt: Date())
        let sample = InterfaceSample.capture()
        if let traffic { result.rates = sample.rates(since: traffic) }
        traffic = sample
        if let disk = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
           let total = disk.volumeTotalCapacity, total > 0, let free = disk.volumeAvailableCapacity {
            result.diskFraction = min(1, max(0, 1 - Double(free) / Double(total)))
        }
        return result
    }

    // MARK: Memory

    /// `pressureLevel`: kern.memorystatus_vm_pressure_level (1 normal, 2 warning, 4 critical; anything else normal).
    public static func memory(totalBytes: UInt64, activePages: UInt64, wiredPages: UInt64, compressedPages: UInt64,
                              pageSize: UInt64, pressureLevel: Int32) -> SystemVitals.Memory {
        let used = min((activePages + wiredPages + compressedPages) * pageSize, totalBytes)
        let pressure: SystemVitals.MemoryPressure = switch pressureLevel {
        case 4...: .critical
        case 2...3: .warning
        default: .normal
        }
        return SystemVitals.Memory(totalBytes: ByteCount(clamping: totalBytes), usedBytes: ByteCount(clamping: used), pressure: pressure)
    }

    static func readMemory() -> SystemVitals.Memory {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        let total = ProcessInfo.processInfo.physicalMemory
        guard result == KERN_SUCCESS else {
            return SystemVitals.Memory(totalBytes: ByteCount(clamping: total), usedBytes: 0, pressure: .normal)
        }
        return memory(totalBytes: total, activePages: UInt64(stats.active_count), wiredPages: UInt64(stats.wire_count),
                      compressedPages: UInt64(stats.compressor_page_count), pageSize: UInt64(pageSize), pressureLevel: level)
    }

    // MARK: CPU

    /// Busy share between two readings; nil when the counters did not move (or went backwards: a reboot).
    public static func load(previous: CPUTicks, current: CPUTicks) -> Double? {
        guard current.total > previous.total, current.busy >= previous.busy else { return nil }
        let busy = Double(current.busy - previous.busy)
        let total = Double(current.total - previous.total)
        return min(max(busy / total, 0), 1)
    }

    static func readCPUTicks() -> CPUTicks? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size)) }
        var busy: UInt64 = 0, total: UInt64 = 0
        let states = Int(CPU_STATE_MAX)
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * states
            let user = UInt64(info[base + Int(CPU_STATE_USER)])
            let system = UInt64(info[base + Int(CPU_STATE_SYSTEM)])
            let nice = UInt64(info[base + Int(CPU_STATE_NICE)])
            let idle = UInt64(info[base + Int(CPU_STATE_IDLE)])
            busy += user + system + nice
            total += user + system + nice + idle
        }
        return CPUTicks(busy: busy, total: total)
    }

    public static func thermal(_ state: ProcessInfo.ThermalState) -> SystemVitals.Thermal {
        switch state {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .nominal
        }
    }

    // MARK: Battery

    /// From one IOKit power source description (IOPSGetPowerSourceDescription); nil unless it is the internal
    /// battery. `percent` is the current capacity when IOKit reports capacities in percent (max 100), else the
    /// current / max ratio.
    public static func battery(from description: [String: Any]) -> SystemVitals.Battery? {
        guard (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { return nil }
        let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
        let max = description[kIOPSMaxCapacityKey] as? Int ?? 100
        let percent = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current
        let onAC = (description[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
        let charging = description[kIOPSIsChargingKey] as? Bool ?? false
        let charged = description[kIOPSIsChargedKey] as? Bool ?? false
        let state: SystemVitals.BatteryState = if !onAC {
            .discharging
        } else if charging {
            .charging
        } else if charged || percent >= 100 {
            .charged
        } else {
            .acPower
        }
        var result = SystemVitals.Battery(percent: percent, state: state)
        result.health = description[kIOPSBatteryHealthKey] as? String
        return result
    }

    static func readBattery() -> SystemVitals.Battery? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            if let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
               let battery = battery(from: description) {
                return battery
            }
        }
        return nil
    }

    // MARK: Network

    public static func network(satisfied: Bool, wifi: Bool, wired: Bool, cellular: Bool) -> SystemVitals.Network {
        guard satisfied else { return .disconnected }
        if wired { return .connected(.wired) }
        if wifi { return .connected(.wifi) }
        if cellular { return .connected(.cellular) }
        return .connected(.other)
    }
}
