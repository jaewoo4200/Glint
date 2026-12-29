// GlintCore engine · SimilarImageGrouping: which image files are candidates, and how fingerprints become groups.
// Pure, so the live scanner and the fake one group the same way. Two pictures are linked when their hashes differ
// in at most `maxDistance` bits and their aspect ratios lie within 4 %; groups are the connected components
// (union-find), so a group's `maxDistance` can exceed the request's.
import Foundation

public enum SimilarImageRules {
    /// Lower-case extensions ImageIO decodes that people keep photos and screenshots in.
    public static let extensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "gif", "webp"]
    /// Files above this are never fingerprinted (a fingerprint streams the file through ImageIO, never reading it
    /// whole into memory).
    public static let maximumBytes: Int64 = 256 * 1024 * 1024
    /// Concurrent decodes: half the cores, at least one and at most four, like the duplicate digests, so the
    /// blocking reads never hold most of the cooperative pool.
    public static func decodeConcurrency(forCores cores: Int) -> Int { min(4, max(1, cores / 2)) }
    public static var defaultDecodeConcurrency: Int { decodeConcurrency(forCores: ProcessInfo.processInfo.activeProcessorCount) }

    public static func isCandidate(name: String, logicalBytes: Int64, isDataless: Bool, request: ClutterRequest) -> Bool {
        guard request.findSimilarImages, !isDataless, logicalBytes >= request.similarMinimumBytes,
              logicalBytes <= maximumBytes else { return false }
        return extensions.contains((name as NSString).pathExtension.lowercased())
    }
}

public enum SimilarImageGrouping {
    public struct Member: Sendable, Hashable {
        public var path: LocationKey
        public var fingerprint: ImageFingerprint
        public var logicalBytes: Int64
        public var allocatedBytes: Int64
        public var birthtimeNanoseconds: Int64

        public init(path: LocationKey, fingerprint: ImageFingerprint, logicalBytes: Int64, allocatedBytes: Int64,
                    birthtimeNanoseconds: Int64) {
            self.path = path
            self.fingerprint = fingerprint
            self.logicalBytes = logicalBytes
            self.allocatedBytes = allocatedBytes
            self.birthtimeNanoseconds = birthtimeNanoseconds
        }

        var aspect: Double { Double(fingerprint.dimensions.width) / Double(fingerprint.dimensions.height) }
    }

    public struct Group: Sendable, Hashable {
        public var members: [Member]     // keeper first
        public var maxDistance: Int
    }

    public static let aspectTolerance = 0.04
    /// How many members the grouping compares between two looks at cancellation.
    static let cancellationStride = 256

    /// Groups of two or more, keeper first, the group whose copies hold the most bytes first. Empty when the task is
    /// cancelled part way (a partial grouping is never shown as complete).
    public static func groups(_ members: [Member], maxDistance: Int) -> [Group] {
        if Task.isCancelled { return [] }
        let sorted = members.sorted { $0.aspect != $1.aspect ? $0.aspect < $1.aspect : $0.path < $1.path }
        var parent = Array(sorted.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for i in sorted.indices {
            if i % cancellationStride == 0, Task.isCancelled { return [] }
            // Sorted by aspect ratio: once j is more than 4 % wider than i, every later j is too.
            var j = i + 1
            while j < sorted.count, sorted[j].aspect * (1 - aspectTolerance) <= sorted[i].aspect {
                if j.isMultiple(of: cancellationStride), Task.isCancelled { return [] }
                if ImageFingerprint.distance(sorted[i].fingerprint.hash, sorted[j].fingerprint.hash) <= maxDistance {
                    let a = root(i), b = root(j)
                    if a != b { parent[b] = a }
                }
                j += 1
            }
        }
        var components: [Int: [Member]] = [:]
        for i in sorted.indices { components[root(i), default: []].append(sorted[i]) }
        var groups = [Group]()
        for component in components.values where component.count > 1 {
            if Task.isCancelled { return [] }
            let ordered = component.sorted(by: keeperFirst)
            guard let distance = measure(ordered, cancellable: true) else { return [] }
            groups.append(Group(members: ordered, maxDistance: distance))
        }
        return groups
            .sorted { a, b in
                let ra = reclaimable(a), rb = reclaimable(b)
                return ra != rb ? ra > rb : a.members[0].path < b.members[0].path
            }
    }

    /// Most pixels, then the larger file, then the older one, then the path.
    public static func keeperFirst(_ a: Member, _ b: Member) -> Bool {
        if a.fingerprint.dimensions.pixelCount != b.fingerprint.dimensions.pixelCount {
            return a.fingerprint.dimensions.pixelCount > b.fingerprint.dimensions.pixelCount
        }
        if a.logicalBytes != b.logicalBytes { return a.logicalBytes > b.logicalBytes }
        if a.birthtimeNanoseconds != b.birthtimeNanoseconds { return a.birthtimeNanoseconds < b.birthtimeNanoseconds }
        return a.path < b.path
    }

    public static func largestDistance(_ members: [Member]) -> Int {
        measure(members, cancellable: false) ?? 0
    }

    private static func measure(_ members: [Member], cancellable: Bool) -> Int? {
        var largest = 0
        for i in members.indices {
            if cancellable && Task.isCancelled { return nil }
            for j in (i + 1)..<members.count {
                largest = max(largest, ImageFingerprint.distance(members[i].fingerprint.hash, members[j].fingerprint.hash))
            }
        }
        return largest
    }

    private static func reclaimable(_ group: Group) -> Int64 {
        group.members.dropFirst().reduce(0) { $0 + $1.allocatedBytes }
    }
}
