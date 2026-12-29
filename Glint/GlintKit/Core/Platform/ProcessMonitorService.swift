// GlintCore platform · ProcessMonitorService: the live ProcessMonitoring. Every pid from proc_listpids, each one
// read with proc_pid_rusage (RUSAGE_INFO_V4: user + system time, phys_footprint), owner from proc_pidinfo, the
// bundle from NSWorkspace when the pid belongs to an application. Two readings `interval` apart give the CPU
// share; the second reading is kept so the next scan can start from it.
import AppKit
import Darwin
import Foundation

public actor ProcessMonitorService: ProcessMonitoring {
    private static let timebase: mach_timebase_info_data_t = {
        var value = mach_timebase_info_data_t()
        mach_timebase_info(&value)
        return value
    }()

    private var lastReadings: [Int32: ProcessRules.Reading]?
    private var lastReadAt: ContinuousClock.Instant?
    private let maxReuseAge: Duration

    /// `maxReuseAge`: a previous reading younger than this serves as the first of the pair, so a rescan from the
    /// screen does not pay the whole interval again.
    public init(maxReuseAge: Duration = .seconds(30)) {
        self.maxReuseAge = maxReuseAge
    }

    public func scan(interval: Duration) async -> ProcessScan {
        let clock = ContinuousClock()
        var first: [Int32: ProcessRules.Reading]
        var firstAt: ContinuousClock.Instant
        if let lastReadings, let lastReadAt, clock.now - lastReadAt < maxReuseAge, clock.now - lastReadAt >= interval {
            first = lastReadings
            firstAt = lastReadAt
        } else {
            first = Self.readAll()
            firstAt = clock.now
            try? await Task.sleep(for: interval)
        }
        let second = Self.readAll()
        let secondAt = clock.now
        lastReadings = second
        lastReadAt = secondAt
        let elapsed = secondAt - firstAt

        let apps = await Self.applicationsByPID()
        let uid = getuid()
        let ownPID = getpid()
        var loads: [ProcessLoad] = []
        loads.reserveCapacity(second.count)
        for (pid, reading) in second {
            let app = apps[pid]
            let name = app?.localizedName ?? reading.path.map { ($0 as NSString).lastPathComponent } ?? reading.shortName ?? "pid \(pid)"
            loads.append(ProcessLoad(pid: pid, name: name, bundleID: app?.bundleIdentifier, bundleURL: app?.bundleURL,
                                     executablePath: reading.path,
                                     cpuCores: ProcessRules.cpuCores(first: first[pid], second: reading, interval: elapsed),
                                     memoryBytes: reading.memoryBytes, ownerUID: reading.ownerUID,
                                     protection: ProcessRules.protection(ownerUID: reading.ownerUID, currentUID: uid,
                                                                         path: reading.path, bundleID: app?.bundleIdentifier,
                                                                         ownPID: ownPID, pid: pid)))
        }
        return ProcessScan(processes: ProcessRules.sorted(loads), interval: elapsed,
                           coreCount: ProcessInfo.processInfo.activeProcessorCount, sampledAt: Date())
    }

    @MainActor
    private static func applicationsByPID() -> [Int32: NSRunningApplication] {
        var byPID: [Int32: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            byPID[app.processIdentifier] = app
        }
        return byPID
    }

    static func readAll() -> [Int32: ProcessRules.Reading] {
        var readings: [Int32: ProcessRules.Reading] = [:]
        for snapshot in RunningAppsService.currentProcesses() {
            guard let reading = read(snapshot) else { continue }
            readings[snapshot.pid] = reading
        }
        return readings
    }

    /// nil when the kernel refuses (a process of another user whose rusage is hidden, or one that exited).
    static func read(_ snapshot: RunningAppsService.ProcessSnapshot) -> ProcessRules.Reading? {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) { pointer -> Int32 in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(snapshot.pid, RUSAGE_INFO_V4, rebound)
            }
        }
        guard status == 0 else { return nil }
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        let got = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(snapshot.pid, PROC_PIDT_SHORTBSDINFO, 0, $0, size)
        }
        guard got == size else { return nil }
        guard let cpuNanoseconds = cpuNanoseconds(userTicks: usage.ri_user_time, systemTicks: usage.ri_system_time,
                                                 numerator: timebase.numer, denominator: timebase.denom) else { return nil }
        return ProcessRules.Reading(pid: snapshot.pid, cpuNanoseconds: cpuNanoseconds,
                                    memoryBytes: ByteCount(clamping: usage.ri_phys_footprint), ownerUID: info.pbsi_uid,
                                    path: snapshot.path, shortName: snapshot.shortName)
    }

    /// proc_pid_rusage CPU counters are Mach absolute-time ticks. Intel's usual 1:1 timebase hides a missing
    /// conversion; Apple silicon's 125:3 timebase would under-report CPU by ~41.7x. Use a wide intermediate so
    /// adding counters and scaling a long-lived process cannot overflow before the final UInt64 saturation.
    static func cpuNanoseconds(userTicks: UInt64, systemTicks: UInt64, numerator: UInt32, denominator: UInt32) -> UInt64? {
        guard numerator > 0, denominator > 0 else { return nil }
        let ticks = UInt128(userTicks) + UInt128(systemTicks)
        return UInt64(clamping: ticks * UInt128(numerator) / UInt128(denominator))
    }
}
