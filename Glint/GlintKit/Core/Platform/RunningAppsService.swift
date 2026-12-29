// GlintCore platform · RunningAppsService: the live RunningAppsProviding. Who might be using an item right now:
// NSWorkspace's running applications first (bundle ID, vendor component, name, executable), then every BSD process
// (proc_listpids + proc_pidpath + proc_name) for command-line owners such as `node` or `docker`. Glint itself is
// skipped, or every cache it holds open would look "in use".
import AppKit
import Darwin
import Foundation
import Synchronization

public struct RunningAppsService: RunningAppsProviding {
    public struct AppSnapshot: Sendable, Hashable {
        public var pid: pid_t
        public var bundleID: String?
        public var localizedName: String?
        public var executableName: String?

        public init(pid: pid_t, bundleID: String?, localizedName: String?, executableName: String?) {
            self.pid = pid
            self.bundleID = bundleID
            self.localizedName = localizedName
            self.executableName = executableName
        }

        public var displayName: String { localizedName ?? executableName ?? bundleID ?? "pid \(pid)" }
    }

    public struct ProcessSnapshot: Sendable, Hashable {
        public var pid: pid_t
        /// Last component of proc_pidpath, or proc_name when the path is not readable.
        public var executableName: String
        public var path: String?
        /// proc_name: p_name, at most 2 * MAXCOMLEN bytes.
        public var shortName: String?

        public init(pid: pid_t, executableName: String, path: String?, shortName: String?) {
            self.pid = pid
            self.executableName = executableName
            self.path = path
            self.shortName = shortName
        }
    }

    private let excludedPID: pid_t?
    private let cache: SnapshotCache

    /// `excludingOwnProcess: false` only for tests that look for the test runner itself. `maxSnapshotAge`: a disposal
    /// batch asks once per item; snapshots this young are reused.
    public init(excludingOwnProcess: Bool = true, maxSnapshotAge: Duration = .milliseconds(500)) {
        excludedPID = excludingOwnProcess ? getpid() : nil
        cache = SnapshotCache(maxAge: maxSnapshotAge)
    }

    public func runningOwner(matching hint: OwnerHint) async -> String? {
        let apps = await cache.apps { await Self.currentApplications() }
        if let name = Self.bestApp(matching: hint, in: apps, excluding: excludedPID) { return name }
        guard hint.executableNames.contains(where: { !$0.isEmpty }) else { return nil }
        let processes = cache.processes { Self.currentProcesses() }
        return Self.bestProcess(named: hint.executableNames, in: processes, excluding: excludedPID)
    }

    // MARK: Matching (pure)

    /// Highest-ranked match: exact bundle ID > bundle ID prefix (helpers: "com.google.chrome.helper") > app name >
    /// executable name > vendor component (the second reverse-DNS component: "google" in "com.google.Chrome").
    /// Case-insensitive throughout. Ties go to the lowest pid.
    public static func bestApp(matching hint: OwnerHint, in apps: [AppSnapshot], excluding excluded: pid_t?) -> String? {
        let ids = Set(hint.bundleIDs.map(fold).filter { !$0.isEmpty })
        let names = Set(hint.appNames.map(fold).filter { !$0.isEmpty })
        let executables = Set(hint.executableNames.map(fold).filter { !$0.isEmpty })
        let vendor = hint.vendorComponent.map(fold).flatMap { $0.isEmpty ? nil : $0 }
        guard !ids.isEmpty || !names.isEmpty || !executables.isEmpty || vendor != nil else { return nil }

        var best: (score: Int, app: AppSnapshot)?
        for app in apps.sorted(by: { $0.pid < $1.pid }) where app.pid != excluded {
            var score = 0
            if let bundleID = app.bundleID.map(fold), !bundleID.isEmpty {
                if ids.contains(bundleID) {
                    score = 5
                } else if ids.contains(where: { bundleID.hasPrefix($0 + ".") }) {
                    score = 4
                } else if ids.isEmpty, let vendor, vendorComponent(of: bundleID) == vendor {
                    // Vendor matching only for hints without bundle IDs (a bare "Google" cache folder); with IDs,
                    // every com.apple.* cache would otherwise match Finder.
                    score = 1
                }
            }
            if score < 3, let name = app.localizedName.map(fold), names.contains(name) { score = 3 }
            if score < 2, let exe = app.executableName.map(fold), executables.contains(exe) { score = 2 }
            if score > 0, score > (best?.score ?? 0) { best = (score, app) }
        }
        return best?.app.displayName
    }

    /// The first process (by pid) whose executable or proc_name equals one of `names`, case-insensitively.
    public static func bestProcess(named names: [String], in processes: [ProcessSnapshot], excluding excluded: pid_t?) -> String? {
        let wanted = Set(names.map(fold).filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return nil }
        for p in processes.sorted(by: { $0.pid < $1.pid }) where p.pid != excluded {
            if wanted.contains(fold(p.executableName)) || p.shortName.map({ wanted.contains(fold($0)) }) == true {
                return p.executableName
            }
        }
        return nil
    }

    /// "com.google.chrome" -> "google".
    static func vendorComponent(of bundleID: String) -> String? {
        let parts = bundleID.split(separator: ".", omittingEmptySubsequences: true)
        return parts.count >= 2 ? String(parts[1]) : nil
    }

    static func fold(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).lowercased()
    }

    // MARK: Snapshots (live)

    /// NSWorkspace is read on the main actor, where its KVO-maintained list is updated.
    @MainActor
    public static func currentApplications() -> [AppSnapshot] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            app.isTerminated ? nil : AppSnapshot(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                                                 localizedName: app.localizedName,
                                                 executableName: app.executableURL?.lastPathComponent)
        }
    }

    /// Every BSD process this user can see (a process whose path cannot be read still reports its proc_name).
    public static func currentProcesses() -> [ProcessSnapshot] {
        let needed = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard needed > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(needed) / MemoryLayout<pid_t>.stride + 64)
        let filled = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, buffer.baseAddress, Int32(clamping: buffer.count))
        }
        guard filled > 0 else { return [] }
        let count = min(pids.count, Int(filled) / MemoryLayout<pid_t>.stride)

        var pathBuffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))   // PROC_PIDPATHINFO_MAXSIZE
        var nameBuffer = [UInt8](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        var result: [ProcessSnapshot] = []
        result.reserveCapacity(count)
        for pid in pids.prefix(count) where pid > 0 {
            let pathLength = pathBuffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
            let path = pathLength > 0 ? String(decoding: pathBuffer.prefix(Int(pathLength)), as: UTF8.self) : nil
            let nameLength = nameBuffer.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
            let short = nameLength > 0 ? String(decoding: nameBuffer.prefix(Int(nameLength)), as: UTF8.self) : nil
            guard let executable = path.map({ ($0 as NSString).lastPathComponent }) ?? short, !executable.isEmpty else {
                continue
            }
            result.append(ProcessSnapshot(pid: pid, executableName: executable, path: path, shortName: short))
        }
        return result
    }
}

/// Reuses an app / process snapshot for `maxAge` so a disposal batch does not walk every process per item.
final class SnapshotCache: Sendable {
    private struct State {
        var apps: (ContinuousClock.Instant, [RunningAppsService.AppSnapshot])?
        var processes: (ContinuousClock.Instant, [RunningAppsService.ProcessSnapshot])?
    }

    private let maxAge: Duration
    private let state = Mutex(State())

    init(maxAge: Duration) { self.maxAge = maxAge }

    func apps(_ fetch: () async -> [RunningAppsService.AppSnapshot]) async -> [RunningAppsService.AppSnapshot] {
        let now = ContinuousClock.now
        if let (taken, cached) = state.withLock({ $0.apps }), taken.duration(to: now) < maxAge { return cached }
        let fresh = await fetch()
        state.withLock { $0.apps = (now, fresh) }
        return fresh
    }

    func processes(_ fetch: () -> [RunningAppsService.ProcessSnapshot]) -> [RunningAppsService.ProcessSnapshot] {
        let now = ContinuousClock.now
        if let (taken, cached) = state.withLock({ $0.processes }), taken.duration(to: now) < maxAge { return cached }
        let fresh = fetch()
        state.withLock { $0.processes = (now, fresh) }
        return fresh
    }
}
