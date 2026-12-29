import Foundation
import Testing
@testable import GlintCore

/// Deterministic pseudo-random values (LCG) so failures reproduce.
struct LCG {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
    }
}

extension BubbleLayoutOptions {
    /// The disk map's values (GlintFeatures builds the same from DSBubble); Core has no defaults of its own.
    static let test = BubbleLayoutOptions(side: 1000, maxBubbles: 40, minFraction: 0.005, padding: 0, nestDepth: 0,
                                          labelMinRadius: 30)
}

@Suite("Circle packing (front chain)")
struct CirclePackingTests {
    static func radii(_ n: Int, seed: UInt64) -> [Double] {
        var rng = LCG(state: seed)
        return (0..<n).map { _ in 1 + Double(rng.next() % 1000) / 1000 * 40 }.sorted(by: >)
    }

    @Test(arguments: [1, 2, 3, 4, 7, 15, 41, 200])
    func noOverlapAndEnclosed(count: Int) {
        let r = Self.radii(count, seed: UInt64(count) * 7919)
        let result = CirclePacker.pack(radii: r)
        #expect(result.circles.count == count)
        for (i, a) in result.circles.enumerated() {
            #expect(abs(a.r - r[i]) < 1e-9, "radius changed at \(i)")
            let reach = (a.x * a.x + a.y * a.y).squareRoot() + a.r
            #expect(reach <= result.enclosingRadius * (1 + 1e-9), "circle \(i) outside the enclosing circle")
            for b in result.circles[(i + 1)...] {
                let d = ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
                #expect(d >= (a.r + b.r) * (1 - 1e-6), "overlap between circles")
            }
        }
    }

    @Test func densityIsReasonable() {
        let r = Self.radii(41, seed: 42)
        let result = CirclePacker.pack(radii: r)
        let filled = r.reduce(0) { $0 + $1 * $1 }
        let density = filled / (result.enclosingRadius * result.enclosingRadius)
        #expect(density > 0.6, "packing density \(density)")
    }

    @Test func enclosingCircleContainsEveryCircle() {
        let circles = [BubbleCircle(x: -5, y: 0, r: 2), BubbleCircle(x: 7, y: 3, r: 1), BubbleCircle(x: 0, y: -9, r: 4)]
        let e = CirclePacker.enclosingCircle(circles)
        for c in circles {
            let reach = ((c.x - e.x) * (c.x - e.x) + (c.y - e.y) * (c.y - e.y)).squareRoot() + c.r
            #expect(reach <= e.r * (1 + 1e-12))
        }
    }
}

@Suite("CirclePacker layout")
struct CirclePackerLayoutTests {
    static func children(_ n: Int, seed: UInt64) -> [BubbleInput] {
        var rng = LCG(state: seed)
        return (0..<n).map { BubbleInput(id: FileTree.NodeID($0), bytes: ByteCount(rng.next() % 5_000_000_000)) }
    }

    static func distance(_ a: BubbleCircle, _ b: BubbleCircle) -> Double {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }

    @Test(arguments: [0, 1, 2, 3, 12, 39, 40, 41, 120])
    func invariants(count: Int) {
        let input = Self.children(count, seed: UInt64(count) &* 104_729 &+ 1)
        let options = BubbleLayoutOptions.test
        let layout = CirclePacker().layout(input, options: options)
        let e = layout.enclosing
        #expect(e == BubbleCircle(x: options.side / 2, y: options.side / 2, r: options.side / 2))
        #expect(layout.bubbles.count <= options.maxBubbles)
        #expect(layout.bubbles.map(\.id) == Array(layout.bubbles.indices))

        // Inside the parent and no overlaps.
        for (i, a) in layout.bubbles.enumerated() {
            #expect(Self.distance(a.circle, e) + a.circle.r <= e.r * (1 + 1e-9), "bubble \(i) outside the level circle")
            for b in layout.bubbles[(i + 1)...] {
                #expect(Self.distance(a.circle, b.circle) >= (a.circle.r + b.circle.r) * (1 - 1e-6), "overlap")
            }
        }

        // Every positive byte is drawn exactly once; zero-byte children are left out.
        let positive = input.filter { $0.bytes > 0 }
        #expect(layout.bubbles.reduce(0) { $0 + $1.bytes } == positive.reduce(0) { $0 + $1.bytes })
        var shown = Set<FileTree.NodeID>()
        var folded = 0
        for bubble in layout.bubbles {
            switch bubble.kind {
            case .node(let id): shown.insert(id)
            case .other(let n, let bytes):
                folded += n
                #expect(bubble.bytes == bytes)
                #expect(bubble.id == layout.bubbles.count - 1, "other must be last")
            }
        }
        #expect(shown.count + folded == positive.count)

        // Size order (largest first), area ∝ bytes.
        let nodes = layout.bubbles.filter { if case .node = $0.kind { true } else { false } }
        #expect(nodes.map(\.bytes) == nodes.map(\.bytes).sorted(by: >))
        if let first = layout.bubbles.first {
            let k = first.circle.r * first.circle.r / Double(first.bytes)
            for b in layout.bubbles { #expect(abs(b.circle.r * b.circle.r / Double(b.bytes) / k - 1) < 1e-9) }
        }
    }

    @Test func deterministicAndOrderIndependent() {
        let input = Self.children(60, seed: 7)
        let a = CirclePacker().layout(input, options: .test)
        let b = CirclePacker().layout(input, options: .test)
        let c = CirclePacker().layout(Array(input.reversed()), options: .test)
        var rng = LCG(state: 99)
        var shuffled = input
        for i in stride(from: shuffled.count - 1, to: 0, by: -1) {
            shuffled.swapAt(i, Int(rng.next() % UInt64(i + 1)))
        }
        #expect(shuffled != input)
        let d = CirclePacker().layout(shuffled, options: .test)
        #expect(a == b)
        #expect(a == c)
        #expect(a == d)
    }

    @Test func equalSizesBreakTiesByNodeID() {
        let input = [BubbleInput(id: 9, bytes: 100), BubbleInput(id: 2, bytes: 100), BubbleInput(id: 5, bytes: 100)]
        let layout = CirclePacker().layout(input, options: .test)
        #expect(layout.bubbles.map(\.kind) == [.node(2), .node(5), .node(9)])
    }

    @Test func foldsPastTheLimitAndUnderMinFraction() {
        var input = (0..<60).map { BubbleInput(id: FileTree.NodeID($0), bytes: ByteCount(1_000_000_000 - $0 * 10_000_000)) }
        input.append(BubbleInput(id: 100, bytes: 10))      // under minFraction
        input.append(BubbleInput(id: 101, bytes: 0))       // left out
        input.append(BubbleInput(id: 102, bytes: -5))      // treated as zero
        let layout = CirclePacker().layout(input, options: .test)
        #expect(layout.bubbles.count == BubbleLayoutOptions.test.maxBubbles)
        guard case .other(let count, let bytes) = layout.bubbles.last?.kind else {
            Issue.record("no other bubble")
            return
        }
        #expect(count == 60 - 39 + 1)
        #expect(bytes == input.filter { $0.id >= 39 && $0.id <= 100 && $0.bytes > 0 }.reduce(0) { $0 + $1.bytes })
    }

    @Test func singleChildFillsTheLevel() {
        let layout = CirclePacker().layout([BubbleInput(id: 1, bytes: 42)], options: .test)
        #expect(layout.bubbles.count == 1)
        let circle = layout.bubbles[0].circle
        #expect(circle.x == 500 && circle.y == 500 && abs(circle.r - 500) < 1e-9)
        #expect(layout.hit(x: 500, y: 500)?.kind == .node(1))
        #expect(layout.hit(x: 0, y: 0) == nil)
    }

    @Test func paddingLeavesAGapBetweenSiblings() {
        var options = BubbleLayoutOptions.test
        options.padding = 6
        let input = Self.children(25, seed: 3)
        let layout = CirclePacker().layout(input, options: options)
        let plain = CirclePacker().layout(input, options: .test)
        #expect(layout.bubbles.map(\.kind) == plain.bubbles.map(\.kind))
        var minimumGap = Double.infinity
        for (i, a) in layout.bubbles.enumerated() {
            #expect(Self.distance(a.circle, layout.enclosing) + a.circle.r <= layout.enclosing.r * (1 + 1e-9))
            for b in layout.bubbles[(i + 1)...] {
                minimumGap = min(minimumGap, Self.distance(a.circle, b.circle) - a.circle.r - b.circle.r)
            }
        }
        #expect(minimumGap > options.padding / 2, "gap \(minimumGap)")
        #expect(minimumGap <= options.padding * (1 + 1e-6), "gap \(minimumGap)")
    }
}
