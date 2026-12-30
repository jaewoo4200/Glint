import Foundation

/// Scoped to one in-flight scan. No filenames or content are persisted.
public final class ClutterSession: @unchecked Sendable {
    private let gate = NSCondition()
    private var paused = false
    private var finished = false
    var didFinish: Bool { gate.withLock { finished } }
    func finish() { gate.withLock { finished = true } }
    private var hits = 0
    private var elapsed: [String: Duration] = [:]
    public init() {}

    public func setPaused(_ value: Bool) {
        gate.lock()
        paused = value
        gate.broadcast()
        gate.unlock()
    }

    // Synchronous file operations run on utility tasks. Use a timed wait so cancellation
    // also wakes a paused scan when its view or stream is torn down.
    func proceed() -> Bool {
        gate.lock()
        defer { gate.unlock() }
        while paused && !Task.isCancelled { _ = gate.wait(until: Date(timeIntervalSinceNow: 0.08)) }
        return !Task.isCancelled
    }

    func hit() { gate.withLock { hits += 1 } }
    public var reused: Int { gate.withLock { hits } }
    func record(_ folder: String, time: Duration) {
        gate.withLock {
            if elapsed.count < 128 || elapsed[folder] != nil { elapsed[folder, default: .zero] += time }
            else if let shortest = elapsed.min(by: { $0.value < $1.value }), shortest.value < time {
                elapsed.removeValue(forKey: shortest.key)
                elapsed[folder] = time
            }
        }
    }
    public var slowFolders: [(String, Double)] {
        gate.withLock { elapsed.sorted { $0.value > $1.value }.prefix(5).map {
            let c = $0.value.components
            return ($0.key, Double(c.seconds) + Double(c.attoseconds) / 1e18)
        } }
    }
}

/// Within one app session only. Still require an open fd and matching stats before
/// and after a hit. Sample digests and complete digests have distinct keys.
final class DigestMemo: @unchecked Sendable {
    struct Key: Hashable {
        let volume, inode: UInt64
        let length: Int64
        let modified, changed, birth, changeNS, birthNS: Int
        let limit: Int?
        init(_ ref: ClutterFileRef, _ st: stat, limit: Int?) {
            volume = ref.fsid
            inode = ref.inode
            length = ref.logicalBytes
            modified = Int(ref.mtimeNanoseconds)
            changed = st.st_ctimespec.tv_sec
            changeNS = st.st_ctimespec.tv_nsec
            birth = st.st_birthtimespec.tv_sec
            birthNS = st.st_birthtimespec.tv_nsec
            self.limit = limit
        }
    }
    private let lock = NSLock()
    private var entries: [Key: String] = [:]
    func read(_ key: Key) -> String? { lock.withLock { entries[key] } }
    func insert(_ value: String, for key: Key) {
        lock.withLock {
            if entries.count >= 32_768 { entries.removeAll(keepingCapacity: true) }
            entries[key] = value
        }
    }
}
