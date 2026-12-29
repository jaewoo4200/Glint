// GlintFakes · FakeImageThumbnails: thumbnails of the fake world's sample pictures, drawn, never decoded.
//
// Public API:
//   FakeImageThumbnails(world:)   ImageThumbnailing. A picture with a `SampleData.imageFingerprints` entry gets a
//                                 thumbnail of its own aspect ratio (longer side min(maxPixelSize, the picture's)):
//                                 an 8×8 grid whose cells follow the bits of its perceptual hash over a tone taken
//                                 from the hash's top byte. Same hash, same pixels; pictures that look alike to the
//                                 scan look alike here. nil for a dataless item, a path without a fingerprint, or
//                                 a non-positive size (as the live service would answer).
import CoreGraphics
import Foundation
import GlintCore

public struct FakeImageThumbnails: ImageThumbnailing {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func thumbnail(for candidate: Candidate, maxPixelSize: Int) async -> ImageThumbnail? {
        guard maxPixelSize > 0, candidate.cloud != .dataless,
              let sample = world.sample.imageFingerprints[candidate.path] else { return nil }
        return Self.draw(sample, maxPixelSize: maxPixelSize)
    }

    private static let grid = 8

    /// The picture's thumbnail size (aspect kept, never upscaled) with the hash's grid drawn into it.
    static func draw(_ sample: SampleImage, maxPixelSize: Int) -> ImageThumbnail? {
        let longer = max(sample.width, sample.height)
        guard longer > 0 else { return nil }
        let scale = min(1, Double(maxPixelSize) / Double(longer))
        let width = max(1, Int((Double(sample.width) * scale).rounded()))
        let height = max(1, Int((Double(sample.height) * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let tone = Double(sample.hash >> 56) / 255
        ctx.setFillColor(CGColor(red: 0.35 + 0.4 * tone, green: 0.55, blue: 0.75 - 0.3 * tone, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cellWidth = Double(width) / Double(grid), cellHeight = Double(height) / Double(grid)
        ctx.setFillColor(CGColor(red: 0.95, green: 0.93, blue: 0.88, alpha: 1))
        for bit in 0..<(grid * grid) where sample.hash & (1 << UInt64(bit)) != 0 {
            let cell = CGRect(x: Double(bit % grid) * cellWidth, y: Double(bit / grid) * cellHeight,
                              width: cellWidth, height: cellHeight)
            ctx.fill(cell)
        }
        return ctx.makeImage().map(ImageThumbnail.init(image:))
    }
}
