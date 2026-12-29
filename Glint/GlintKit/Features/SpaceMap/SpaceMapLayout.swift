import Foundation

/// Fills a wide (or tall) bubble field with a packing made for a square (DESIGN.md §10.8; audit: the square of the short
/// side left about 90 pt of bare panel on each side). The packer encloses the level in a circle, so a 600 × 380 field
/// showed a 380 pt disc in the middle. Here the square packing of the short side is spread over the field: positions
/// stretch along the long axis, every radius grows by one common factor (areas stay ∝ bytes; no bubble gets smaller,
/// so every label still fits), pairwise pushes remove any overlap, and the result is scaled to fill the field.
/// Deterministic (same input, same output), cheap at the 25 or so bubbles a level draws, and run only when the layout
/// cache misses (a new level, rows or quantized size), never per frame.
enum BubbleSpread {
    struct Circle: Equatable {
        var x: Double
        var y: Double
        var r: Double
    }

    /// `circles` are a packing in the `min(width, height)` square (origin top-left). Returns the same circles, in the
    /// same order, placed in the `width` × `height` rect with at least `gap` between neighbours.
    static func fit(_ circles: [Circle], width: Double, height: Double, gap: Double) -> [Circle] {
        let side = min(width, height)
        let centred = circles.map { Circle(x: $0.x + (width - side) / 2, y: $0.y + (height - side) / 2, r: $0.r) }
        guard circles.count > 1, side > 0, abs(width - height) >= 1 else { return centred }
        let ratio = max(width, height) / side
        let wide = width >= height
        let cx = width / 2, cy = height / 2
        // Try the most growth first and back off; the square packing itself (growth 1, stretched) almost always settles,
        // and the plain centred square is the fallback that is always overlap-free.
        for growth in [ratio.squareRoot(), pow(ratio, 0.35), pow(ratio, 0.2), 1] {
            var placed = centred.map { c -> Circle in
                let sx = wide ? ratio : growth, sy = wide ? growth : ratio
                return Circle(x: cx + (c.x - cx) * sx, y: cy + (c.y - cy) * sy, r: c.r * growth)
            }
            if relax(&placed, width: width, height: height, gap: gap) {
                return fill(placed, width: width, height: height)
            }
        }
        return centred
    }

    /// Pairwise pushes until no two circles are closer than `gap` and every circle lies inside the rect. Bigger circles
    /// move less (the push is split by area). False when it cannot settle.
    static func relax(_ c: inout [Circle], width: Double, height: Double, gap: Double, iterations: Int = 120) -> Bool {
        guard c.allSatisfy({ 2 * $0.r <= min(width, height) }) else { return false }
        clamp(&c, width: width, height: height)
        for _ in 0..<iterations {
            var moved = false
            for i in c.indices {
                for j in c.indices where j > i {
                    let dx = c[j].x - c[i].x, dy = c[j].y - c[i].y
                    let d = (dx * dx + dy * dy).squareRoot()
                    let need = c[i].r + c[j].r + gap
                    guard d < need - 0.01 else { continue }
                    let (ux, uy): (Double, Double) = d > 1e-6 ? (dx / d, dy / d) : (width >= height ? (1, 0) : (0, 1))
                    let push = need - d
                    let ai = c[i].r * c[i].r, aj = c[j].r * c[j].r
                    let shareI = aj / max(ai + aj, 1e-9)
                    c[i].x -= ux * push * shareI
                    c[i].y -= uy * push * shareI
                    c[j].x += ux * push * (1 - shareI)
                    c[j].y += uy * push * (1 - shareI)
                    moved = true
                }
            }
            clamp(&c, width: width, height: height)
            if !moved { return true }
        }
        // Accept what is left if nothing overlaps and the gaps kept at least half their width.
        return minimumGap(c) >= gap / 2
    }

    /// The smallest edge-to-edge distance between two circles (negative: they overlap).
    static func minimumGap(_ c: [Circle]) -> Double {
        var smallest = Double.infinity
        for i in c.indices {
            for j in c.indices where j > i {
                let dx = c[j].x - c[i].x, dy = c[j].y - c[i].y
                smallest = min(smallest, (dx * dx + dy * dy).squareRoot() - c[i].r - c[j].r)
            }
        }
        return smallest
    }

    private static func clamp(_ c: inout [Circle], width: Double, height: Double) {
        for i in c.indices {
            c[i].x = min(max(c[i].x, c[i].r), width - c[i].r)
            c[i].y = min(max(c[i].y, c[i].r), height - c[i].r)
        }
    }

    /// One uniform scale about the cluster's centre so its bounding box meets the field (gaps and radii scale alike).
    private static func fill(_ c: [Circle], width: Double, height: Double) -> [Circle] {
        guard let minX = c.map({ $0.x - $0.r }).min(), let maxX = c.map({ $0.x + $0.r }).max(),
              let minY = c.map({ $0.y - $0.r }).min(), let maxY = c.map({ $0.y + $0.r }).max(),
              maxX > minX, maxY > minY else { return c }
        // Never below 1: the cluster already lies inside the field, and shrinking by a rounding error would drop a
        // bubble a hair under the label radius.
        let scale = max(min(width / (maxX - minX), height / (maxY - minY)), 1)
        let bx = (minX + maxX) / 2, by = (minY + maxY) / 2
        return c.map { Circle(x: width / 2 + ($0.x - bx) * scale, y: height / 2 + ($0.y - by) * scale, r: $0.r * scale) }
    }
}
