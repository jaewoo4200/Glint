import Foundation

/// Scoped to one in-flight scan. No filenames or content are persisted.
public final class ClutterSession: @unchecked Sendable {
    private let gate = NSCondition()
    private var paused = false
    private var pauseStart: ContinuousClock.Instant?
    private var pausedDuration = Duration.zero
    private let began = ContinuousClock.now
    private var builds = 0
    private var activeDuration: Duration {
        began.duration(to: pauseStart ?? .now) - pausedDuration
    }
    public var activeSeconds: Double {
        gate.withLock { Self.seconds(activeDuration) }
    }
    public var pausedSeconds: Double {
        gate.withLock { Self.seconds(pausedDuration + (pauseStart?.duration(to: .now) ?? .zero)) }
    }
    private static func seconds(_ t: Duration) -> Double {
        Double(t.components.seconds) + Double(t.components.attoseconds) / 1e18
    }
    func sawBuildFolder() { gate.withLock { builds += 1 } }
    public var buildFolders: Int { gate.withLock { builds } }

    private var finished = false
    var didFinish: Bool { gate.withLock { finished } }
    func finish() { gate.withLock { finished = true } }
    private var hits = 0
    private var elapsed: [String: Duration] = [:]
    public init() {}

    public func setPaused(_ value: Bool) {
        gate.lock()
        if value && !paused { pauseStart = .now }
        if !value, let start = pauseStart { pausedDuration += start.duration(to: .now); pauseStart = nil }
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
    struct Key: Hashable, Codable {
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
    // No paths or file names. A cache hit is a hint for grouping, never authorization to remove.
    private let persistence = NSLock()
    private let url: URL?
    private var loaded = false
    private var dirty = false
    private var lastSnapshot: Date?
    var modifiedAfter: Int64? {
        lock.withLock { lastSnapshot.map { Int64($0.timeIntervalSince1970 * 1e9) } }
    }
    private struct Snapshot: Codable {
        let version: Int
        let saved: Date
        let entries: [Key: String]
    }
    init(url: URL? = nil) { self.url = url }

    func prepare() {
        guard let url else { return }
        persistence.withLock {
            guard !loaded else { return }
            loaded = true
            guard let data = ClutterContent.smallFile(atPath: url.path, maxBytes: 16 << 20),
                  let value = try? JSONDecoder().decode(Snapshot.self, from: data),
                  value.version == 1, (-604800...0).contains(value.saved.timeIntervalSinceNow),
                  value.entries.count <= 32768,
                  value.entries.values.allSatisfy({ $0.utf8.count == 64 && $0.allSatisfy(\.isHexDigit) })
            else { return }
            lock.withLock { entries = value.entries; lastSnapshot = value.saved }
        }
    }

    func flush() {
        guard let url else { return }
        persistence.withLock {
            let snapshot = lock.withLock { () -> Snapshot? in
                guard dirty else { return nil }
                dirty = false
                let saved = Date()
                lastSnapshot = saved
                return Snapshot(version: 1, saved: saved, entries: entries)
            }
            guard let snapshot else { return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch { lock.withLock { dirty = true } }
        }
    }

    private let lock = NSLock()
    private var entries: [Key: String] = [:]
    func read(_ key: Key) -> String? { lock.withLock { entries[key] } }
    func insert(_ value: String, for key: Key) {
        lock.withLock {
            dirty = true
            if entries.count >= 32_768 {
                // Retain a working set instead of dropping every entry after a large scan.
                for key in Array(entries.keys.prefix(4096)) { entries.removeValue(forKey: key) }
            }
            entries[key] = value
        }
    }
}
