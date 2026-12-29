// File ranking is stable for equal sizes. The root is the worst retained entry.
// Keep just K file references and the folded count and bytes, even for a flat directory.
struct LargestFiles {
    private struct Item {
        let file: DirectoryEntry
        let order: Int
        func precedes(_ other: Item) -> Bool {
            file.allocatedBytes == other.file.allocatedBytes
                ? order < other.order : file.allocatedBytes > other.file.allocatedBytes
        }
    }

    private let limit: Int
    private var heap: [Item] = []
    private(set) var otherCount = 0
    private(set) var otherBytes: Int64 = 0

    init(limit: Int) { self.limit = max(0, limit) }

    mutating func insert(_ file: DirectoryEntry) {
        let next = Item(file: file, order: heap.count + otherCount)
        if heap.count < limit {
            var i = heap.count
            heap.append(next)
            while i > 0 {
                let parent = (i - 1) / 2
                guard heap[parent].precedes(next) else { break }
                heap[i] = heap[parent]
                i = parent
            }
            heap[i] = next
            return
        }
        otherCount += 1
        guard limit > 0, next.precedes(heap[0]) else {
            otherBytes += file.allocatedBytes
            return
        }
        otherBytes += heap[0].file.allocatedBytes
        var i = 0
        while 2 * i + 1 < heap.count {
            var child = 2 * i + 1
            if child + 1 < heap.count, heap[child].precedes(heap[child + 1]) { child += 1 }
            guard next.precedes(heap[child]) else { break }
            heap[i] = heap[child]
            i = child
        }
        heap[i] = next
    }

    var ranked: [DirectoryEntry] { heap.sorted { $0.precedes($1) }.map(\.file) }
}
