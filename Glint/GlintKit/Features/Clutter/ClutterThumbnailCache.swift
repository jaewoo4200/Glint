// GlintFeatures · Clutter · ClutterThumbnailCache: the similar tab's drawn thumbnails, at most `capacity` of them,
// the least recently used dropped first.
import GlintCore

struct ClutterThumbnailCache<Value> {
    let capacity: Int
    private var values: [LocationKey: Value] = [:]
    /// Keys from least to most recently used.
    private var recency: [LocationKey] = []

    init(capacity: Int) { self.capacity = max(1, capacity) }

    var count: Int { values.count }

    /// The cached value, which becomes the most recently used.
    mutating func value(for key: LocationKey) -> Value? {
        guard let value = values[key] else { return nil }
        touch(key)
        return value
    }

    mutating func insert(_ value: Value, for key: LocationKey) {
        values[key] = value
        touch(key)
        while recency.count > capacity {
            values[recency.removeFirst()] = nil
        }
    }

    mutating func removeAll() {
        values = [:]
        recency = []
    }

    private mutating func touch(_ key: LocationKey) {
        if let index = recency.lastIndex(of: key) { recency.remove(at: index) }
        recency.append(key)
    }
}
