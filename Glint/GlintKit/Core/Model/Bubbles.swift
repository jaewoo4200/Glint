// GlintCore model · Bubbles: the bubble map's geometry . Pure values, no SwiftUI; live: CirclePacker (Core/Layout).
import Foundation

public struct BubbleInput: Sendable, Hashable {
    public var id: FileTree.NodeID
    public var bytes: ByteCount

    public init(id: FileTree.NodeID, bytes: ByteCount) {
        self.id = id
        self.bytes = bytes
    }
}

/// A circle in layout space. Not called `Circle`: Features imports SwiftUI next to GlintCore.
public struct BubbleCircle: Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var r: Double

    public init(x: Double, y: Double, r: Double) {
        self.x = x
        self.y = y
        self.r = r
    }
}

public enum BubbleKind: Sendable, Hashable {
    case node(FileTree.NodeID)
    case other(count: Int, bytes: ByteCount)
}

public struct Bubble: Sendable, Identifiable, Hashable {
    public var id: Int                 // position in BubbleLayout.bubbles
    public var kind: BubbleKind
    public var bytes: ByteCount
    public var circle: BubbleCircle
    public var depth: Int              // 0 = child of the current folder

    public init(id: Int, kind: BubbleKind, bytes: ByteCount, circle: BubbleCircle, depth: Int) {
        self.id = id
        self.kind = kind
        self.bytes = bytes
        self.circle = circle
        self.depth = depth
    }
}

/// No defaults here: GlintFeatures builds `BubbleLayoutOptions.diskMap` from DSBubble (1000, 40, 0.005, 30 pt),
/// so the constants have one source and Core never depends on Features.
public struct BubbleLayoutOptions: Sendable, Hashable {
    /// Layout space is a `side` × `side` square; the Canvas scales it.
    public var side: Double
    /// Bubbles per level INCLUDING the "other" bubble.
    public var maxBubbles: Int
    /// Children smaller than this share of the level fold into "other".
    public var minFraction: Double
    /// Gap between siblings in layout space. 0: siblings touch and the view draws the separation ring.
    public var padding: Double
    /// 1 = draw grandchildren too (keep the total < ~1000). The caller lays out each level with its own call.
    public var nestDepth: Int
    /// Screen radius from which a bubble gets a label. Carried for the view; the packer ignores it.
    public var labelMinRadius: Double

    public init(side: Double, maxBubbles: Int, minFraction: Double, padding: Double, nestDepth: Int,
                labelMinRadius: Double) {
        self.side = side
        self.maxBubbles = maxBubbles
        self.minFraction = minFraction
        self.padding = padding
        self.nestDepth = nestDepth
        self.labelMinRadius = labelMinRadius
    }
}

/// Bubbles in size order (largest first, ties by NodeID), "other" last: the same order as the list and VoiceOver.
public struct BubbleLayout: Sendable, Hashable {
    public var bubbles: [Bubble]
    /// The level's outer circle: centred in the layout square, radius side / 2 (also when there are no bubbles).
    public var enclosing: BubbleCircle

    public init(bubbles: [Bubble], enclosing: BubbleCircle) {
        self.bubbles = bubbles
        self.enclosing = enclosing
    }

    public func hit(x: Double, y: Double) -> Bubble? {
        bubbles.last { b in
            let dx = x - b.circle.x, dy = y - b.circle.y
            return dx * dx + dy * dy <= b.circle.r * b.circle.r
        }
    }
}

public protocol BubbleLayoutComputing: Sendable {
    /// Front-chain sibling packing (Wang et al. 2006) + iterative enclosing circle. Area ∝ bytes.
    func layout(_ children: [BubbleInput], options: BubbleLayoutOptions) -> BubbleLayout
}
