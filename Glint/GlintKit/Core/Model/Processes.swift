// GlintCore model · Processes: the "무거운 프로세스" section of 성능 (research/DECISIONS.md D7-3, SYNTHESIS §f.6). One
// scan = two readings of every visible process a short interval apart; the CPU share is the delta. Quitting goes
// through `AppProcessControlling` (apps: NSRunningApplication.terminate; helpers: SIGTERM, same uid), never from
// here, and only after the confirm sheet. Protected rows are shown but never actionable.
import Foundation

public enum ProcessProtection: String, Codable, Sendable, Hashable {
    /// Owned by root or another user, or an Apple system program: Glint cannot and must not touch it.
    case system
    /// Glint itself and its helpers.
    case glint
}

public struct ProcessLoad: Sendable, Hashable, Identifiable {
    public var pid: Int32
    public var name: String
    public var bundleID: BundleID?
    public var bundleURL: URL?
    public var executablePath: String?
    /// Busy cores over the interval: 1.0 = one core fully busy, 2.0 = two (Activity Monitor's "% CPU" / 100).
    public var cpuCores: Double
    /// phys_footprint: the number Activity Monitor's Memory column shows.
    public var memoryBytes: ByteCount
    public var ownerUID: UInt32
    public var protection: ProcessProtection?

    public init(pid: Int32, name: String, bundleID: BundleID? = nil, bundleURL: URL? = nil, executablePath: String? = nil,
                cpuCores: Double, memoryBytes: ByteCount, ownerUID: UInt32, protection: ProcessProtection? = nil) {
        self.pid = pid
        self.name = name
        self.bundleID = bundleID
        self.bundleURL = bundleURL
        self.executablePath = executablePath
        self.cpuCores = cpuCores
        self.memoryBytes = memoryBytes
        self.ownerUID = ownerUID
        self.protection = protection
    }

    public var id: Int32 { pid }
    /// A process with a bundle is quit through NSRunningApplication; the rest are helpers (SIGTERM).
    public var isApp: Bool { bundleURL != nil }
    public var isActionable: Bool { protection == nil }
}

public struct ProcessScan: Sendable, Hashable {
    /// Every process the user can see, busiest first (cpu, then memory).
    public var processes: [ProcessLoad]
    public var interval: Duration
    public var coreCount: Int
    public var sampledAt: Date

    public init(processes: [ProcessLoad], interval: Duration, coreCount: Int, sampledAt: Date) {
        self.processes = processes
        self.interval = interval
        self.coreCount = coreCount
        self.sampledAt = sampledAt
    }

    /// The rows worth showing: at least `minimumCPU` cores busy or `minimumMemory` resident, actionable or not.
    public func heavy(minimumCPU: Double = 0.25, minimumMemory: ByteCount = 1 << 30) -> [ProcessLoad] {
        processes.filter { $0.cpuCores >= minimumCPU || $0.memoryBytes >= minimumMemory }
    }
}

public protocol ProcessMonitoring: Sendable {
    /// Two readings `interval` apart (the first scan of a session pays the whole interval; later scans may reuse
    /// the previous reading as the first one).
    func scan(interval: Duration) async -> ProcessScan
}
