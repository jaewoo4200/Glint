// GlintCore engine · ProcessRules: pure rules behind the heavy-process list. Who may be quit (same uid, not Apple's
// system programs, not Glint), and how two readings of one process become its CPU share.
import Foundation

public enum ProcessRules {
    /// One raw reading of a process: cumulative CPU time (user + system) and resident memory.
    public struct Reading: Sendable, Hashable {
        public var pid: Int32
        public var cpuNanoseconds: UInt64
        public var memoryBytes: ByteCount
        public var ownerUID: UInt32
        public var path: String?
        public var shortName: String?

        public init(pid: Int32, cpuNanoseconds: UInt64, memoryBytes: ByteCount, ownerUID: UInt32, path: String? = nil,
                    shortName: String? = nil) {
            self.pid = pid
            self.cpuNanoseconds = cpuNanoseconds
            self.memoryBytes = memoryBytes
            self.ownerUID = ownerUID
            self.path = path
            self.shortName = shortName
        }
    }

    public static let systemProgramPrefixes = LoginItemRules.appleProgramPrefixes + ["/sbin/", "/Library/Apple/"]

    public static func protection(ownerUID: UInt32, currentUID: UInt32, path: String?, bundleID: BundleID?,
                                  ownPID: Int32, pid: Int32, ownBundleID: BundleID = AppPaths.bundleID) -> ProcessProtection? {
        if pid == ownPID || bundleID == ownBundleID || bundleID?.hasPrefix(ownBundleID + ".") == true { return .glint }
        if ownerUID != currentUID { return .system }
        if let path, systemProgramPrefixes.contains(where: { path.hasPrefix($0) }) { return .system }
        return nil
    }

    /// CPU cores busy between two readings of the same pid; a pid that was reused (less cumulative time than
    /// before) or absent from the first reading counts as 0.
    public static func cpuCores(first: Reading?, second: Reading, interval: Duration) -> Double {
        guard let first, first.pid == second.pid, second.cpuNanoseconds >= first.cpuNanoseconds else { return 0 }
        let seconds = Double(interval.components.seconds) + Double(interval.components.attoseconds) / 1e18
        guard seconds > 0 else { return 0 }
        return Double(second.cpuNanoseconds - first.cpuNanoseconds) / 1e9 / seconds
    }

    /// Busiest first: CPU, then memory, then pid for a stable order.
    public static func sorted(_ loads: [ProcessLoad]) -> [ProcessLoad] {
        loads.sorted {
            if $0.cpuCores != $1.cpuCores { return $0.cpuCores > $1.cpuCores }
            if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
            return $0.pid < $1.pid
        }
    }
}
