import Foundation

/// Sibling circle packing for the disk map (the disk map).
///
/// Algorithm: the *front-chain* method of Wang, Wang, Dai and Wang, "Visualization of large hierarchical
/// data by circle packing" (CHI 2006), written from the paper's description:
///
/// 1. Circles 0 and 1 are placed tangent on the x axis, circle 2 tangent to both. These three form the
///    front chain, a cyclic doubly linked list in counter-clockwise order around the origin.
/// 2. Each next circle is placed tangent to the chain edge (m, n) whose radius-weighted midpoint is closest
///    to the origin, on the outer side of that edge.
/// 3. If it overlaps another chain circle, the chain is cut: searching outward from n (forward) and from m
///    (backward), whichever side has walked the smaller total radius goes next. An overlap found forward
///    replaces n, one found backward replaces m; the circles in between leave the chain (they are now
///    enclosed). The circle is placed again until it overlaps nothing on the chain.
/// 4. The circle is inserted between m and n.
///
/// Feeding circles largest first puts the big ones near the middle. The result is then centred on its
/// enclosing circle, found with the Bădoiu–Clarkson iteration (move the centre a shrinking step towards
/// the farthest point): every circle is always fully inside (the radius is the true farthest reach),
/// only the centre is approximate (error shrinks like 1/√iterations, invisible at 200 steps).
///
/// Pure value code: no state, no clock, no randomness. The same input always gives the same layout.
public struct CirclePacker: BubbleLayoutComputing {
    public init() {}

    /// One level of the map: children sorted by bytes (largest first, ties by NodeID), at most
    /// `maxBubbles - 1` of them shown, the rest (and every child under `minFraction` of the level) folded into
    /// one trailing "other" bubble. Zero-byte children are left out. Radius ∝ √bytes, scaled so the packing's
    /// enclosing circle is the layout square's inscribed circle.
    public func layout(_ children: [BubbleInput], options: BubbleLayoutOptions) -> BubbleLayout {
        let side = options.side
        let mid = side / 2
        let enclosing = BubbleCircle(x: mid, y: mid, r: mid)
        let total = children.reduce(ByteCount(0)) { $0 + max($1.bytes, 0) }

        let sized = children.filter { $0.bytes > 0 }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id }
        var shown: [(kind: BubbleKind, bytes: ByteCount)] = []
        var foldedCount = 0
        var foldedBytes: ByteCount = 0
        let limit = max(options.maxBubbles - 1, 1)
        for child in sized {
            let share = total > 0 ? Double(child.bytes) / Double(total) : 0
            if shown.count < limit, share >= options.minFraction {
                shown.append((.node(child.id), child.bytes))
            } else {
                foldedCount += 1
                foldedBytes += child.bytes
            }
        }
        if foldedCount > 0 { shown.append((.other(count: foldedCount, bytes: foldedBytes), foldedBytes)) }

        let radii = shown.map { Double($0.bytes).squareRoot() }
        let packed = Self.pack(radii: radii, gap: options.padding, side: side)
        let scale = packed.enclosingRadius > 0 ? side / 2 / packed.enclosingRadius : 1
        let bubbles = zip(shown, packed.circles).enumerated().map { index, pair in
            let (entry, circle) = pair
            return Bubble(id: index, kind: entry.kind, bytes: entry.bytes,
                          circle: BubbleCircle(x: mid + circle.x * scale, y: mid + circle.y * scale, r: circle.r * scale),
                          depth: 0)
        }
        return BubbleLayout(bubbles: bubbles, enclosing: enclosing)
    }

    /// Packing with a gap of about `gap` layout units (after scaling to `side`) between siblings and between
    /// the outer ring and the bubbles. Like d3's pack padding: a first pass finds the scale, a second packs
    /// radii inflated by gap / 2 at that scale. The returned circles keep their own radii (area ∝ bytes).
    static func pack(radii: [Double], gap: Double, side: Double) -> (circles: [BubbleCircle], enclosingRadius: Double) {
        let plain = pack(radii: radii)
        guard gap > 0, plain.enclosingRadius > 0, side > 0 else { return plain }
        let inflate = gap / 2 / (side / 2 / plain.enclosingRadius)
        let padded = pack(radii: radii.map { max($0, 0) + inflate })
        let circles = zip(padded.circles, radii).map { BubbleCircle(x: $0.x, y: $0.y, r: max($1, 0)) }
        return (circles, padded.enclosingRadius)
    }

    /// Packs circles with the given radii (any order; pass largest first for a centred look).
    /// Returns centres in input order, translated so the enclosing circle is centred on the origin,
    /// plus the enclosing circle's radius.
    public static func pack(radii: [Double]) -> (circles: [BubbleCircle], enclosingRadius: Double) {
        var c = radii.map { BubbleCircle(x: 0, y: 0, r: max($0, 0)) }
        switch c.count {
        case 0:
            return ([], 0)
        case 1:
            return (c, c[0].r)
        default:
            break
        }

        // Step 1: the first two, tangent on the x axis.
        c[0].x = -c[1].r
        c[1].x = c[0].r
        if c.count == 2 { return centred(c) }

        // The third closes the first triangle: on the left of 0 → 1, i.e. above the axis, so 0 → 1 → 2 is CCW.
        place(&c, 2, outsideEdgeFrom: 1, to: 0)
        var next = Array(repeating: 0, count: c.count)
        var prev = Array(repeating: 0, count: c.count)
        link(&next, &prev, 0, 1)
        link(&next, &prev, 1, 2)
        link(&next, &prev, 2, 0)
        var anchor = 2 // any circle known to be on the chain

        for i in 3..<c.count {
            // Step 2: the chain edge closest to the origin.
            var m = anchor
            var bestDistance = Double.infinity
            var k = anchor
            repeat {
                let a = c[k]
                let b = c[next[k]]
                let w = a.r + b.r
                let mx = w > 0 ? (a.x * b.r + b.x * a.r) / w : (a.x + b.x) / 2
                let my = w > 0 ? (a.y * b.r + b.y * a.r) / w : (a.y + b.y) / 2
                let d = mx * mx + my * my
                if d < bestDistance {
                    bestDistance = d
                    m = k
                }
                k = next[k]
            } while k != anchor
            var n = next[m]

            // Step 3: place, then cut the chain at the first overlap until nothing overlaps.
            placing: while true {
                place(&c, i, outsideEdgeFrom: m, to: n)
                var forward = next[n]
                var backward = prev[m]
                var walkedForward = 0.0
                var walkedBackward = 0.0
                // The open arc strictly between n and m (going forward from n) holds the candidates.
                while forward != m && backward != n {
                    if walkedForward <= walkedBackward {
                        if overlaps(c[forward], c[i]) {
                            n = forward
                            link(&next, &prev, m, n)
                            continue placing
                        }
                        walkedForward += c[forward].r
                        if forward == backward { break }
                        forward = next[forward]
                    } else {
                        if overlaps(c[backward], c[i]) {
                            m = backward
                            link(&next, &prev, m, n)
                            continue placing
                        }
                        walkedBackward += c[backward].r
                        if backward == forward { break }
                        backward = prev[backward]
                    }
                }
                break
            }

            // Step 4: insert between m and n.
            link(&next, &prev, m, i)
            link(&next, &prev, i, n)
            anchor = i
        }
        return centred(c)
    }

    /// Places circle `i` tangent to circles `a` and `b`, on the right-hand (outer) side of the edge a → b.
    static func place(_ c: inout [BubbleCircle], _ i: Int, outsideEdgeFrom a: Int, to b: Int) {
        let ca = c[a], cb = c[b], r = c[i].r
        let dx = cb.x - ca.x, dy = cb.y - ca.y
        let d = max((dx * dx + dy * dy).squareRoot(), 1e-12)
        let ra = ca.r + r, rb = cb.r + r
        // Distance along a → b to the foot of the new centre, then the perpendicular height.
        let along = (d * d + ra * ra - rb * rb) / (2 * d)
        let height = max(ra * ra - along * along, 0).squareRoot()
        let ux = dx / d, uy = dy / d
        c[i].x = ca.x + along * ux + height * uy
        c[i].y = ca.y + along * uy - height * ux
    }

    static func link(_ next: inout [Int], _ prev: inout [Int], _ a: Int, _ b: Int) {
        next[a] = b
        prev[b] = a
    }

    /// True when two circles overlap by more than a relative epsilon (tangent circles do not overlap).
    static func overlaps(_ a: BubbleCircle, _ b: BubbleCircle) -> Bool {
        let reach = a.r + b.r - 1e-9 * max(a.r, b.r, 1)
        let dx = b.x - a.x, dy = b.y - a.y
        return reach > 0 && reach * reach > dx * dx + dy * dy
    }

    static func centred(_ c: [BubbleCircle]) -> ([BubbleCircle], Double) {
        let e = enclosingCircle(c)
        return (c.map { BubbleCircle(x: $0.x - e.x, y: $0.y - e.y, r: $0.r) }, e.r)
    }

    /// Enclosing circle of circles (Bădoiu–Clarkson). The returned radius always encloses every circle.
    public static func enclosingCircle(_ c: [BubbleCircle], iterations: Int = 200) -> BubbleCircle {
        guard !c.isEmpty else { return BubbleCircle(x: 0, y: 0, r: 0) }
        var cx = c.reduce(0) { $0 + $1.x } / Double(c.count)
        var cy = c.reduce(0) { $0 + $1.y } / Double(c.count)

        func farthest() -> (reach: Double, x: Double, y: Double) {
            var best = (reach: -1.0, x: cx, y: cy)
            for k in c {
                let dx = k.x - cx, dy = k.y - cy
                let d = (dx * dx + dy * dy).squareRoot()
                let reach = d + k.r
                if reach > best.reach {
                    best = d < 1e-12 ? (reach, k.x + k.r, k.y) : (reach, k.x + dx / d * k.r, k.y + dy / d * k.r)
                }
            }
            return best
        }

        for step in 1...max(iterations, 1) {
            let f = farthest()
            let t = 1 / Double(step + 1)
            cx += (f.x - cx) * t
            cy += (f.y - cy) * t
        }
        return BubbleCircle(x: cx, y: cy, r: farthest().reach)
    }
}
