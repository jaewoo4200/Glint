// GlintCore engine · ImageFingerprint: a perceptual hash (the public pHash idea) of one picture.
// ImageIO thumbnail with the EXIF orientation applied → 32×32 grayscale → 2-D DCT-II → the top-left 8×8 block
// → one bit per coefficient: above the median of the 63 AC coefficients. The DC bit is always 0 (it only says how
// bright the picture is). Two pictures look alike when few bits differ (Hamming distance).
import CoreGraphics
import Foundation
import ImageIO

public struct ImageFingerprint: Sendable, Hashable {
    public var hash: UInt64
    public var dimensions: ImageDimensions

    public init(hash: UInt64, dimensions: ImageDimensions) {
        self.hash = hash
        self.dimensions = dimensions
    }

    static let side = 32
    static let block = 8
    /// The thumbnail ImageIO decodes before the 32×32 reduction (keeps big pictures cheap to decode).
    static let thumbnailMaxPixels = 256

    public static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    /// What fingerprinting one picture gave: a fingerprint, a picture too small to compare (not a failure), or one
    /// that could not be read or decoded.
    enum Reading: Sendable, Hashable {
        case fingerprint(ImageFingerprint)
        case tooSmall
        case unreadable
    }

    /// nil when ImageIO cannot read the data or the picture's shorter side (as shown) is below `minimumShortSide`.
    public static func make(imageData: Data, minimumShortSide: Int) -> ImageFingerprint? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(imageData as CFData, sourceOptions) else { return nil }
        if case .fingerprint(let made) = reading(source, minimumShortSide: minimumShortSide) { return made }
        return nil
    }

    /// Fingerprints the picture a source reads (from memory or streamed from a file).
    static func reading(_ source: CGImageSource, minimumShortSide: Int) -> Reading {
        guard CGImageSourceGetCount(source) > 0, let dimensions = orientedDimensions(source) else { return .unreadable }
        guard min(dimensions.width, dimensions.height) >= minimumShortSide else { return .tooSmall }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixels,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary),
              let gray = grayscale(thumbnail) else { return .unreadable }
        return .fingerprint(ImageFingerprint(hash: hash(gray: gray), dimensions: dimensions))
    }

    /// The hash of a `side`×`side` grayscale picture, row-major.
    static func hash(gray: [Double]) -> UInt64 {
        let coefficients = lowFrequencies(gray)
        let median = coefficients.dropFirst().sorted()[(block * block - 1) / 2]
        var bits: UInt64 = 0
        for index in 1..<coefficients.count where coefficients[index] > median {
            bits |= 1 << UInt64(index)
        }
        return bits
    }

    // MARK: Private

    private static func orientedDimensions(_ source: CGImageSource) -> ImageDimensions? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let quarterTurn = (5...8).contains(orientation)
        return quarterTurn ? ImageDimensions(width: height, height: width) : ImageDimensions(width: width, height: height)
    }

    /// The picture drawn over white into a `side`×`side` 8-bit gray bitmap.
    private static func grayscale(_ image: CGImage) -> [Double]? {
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        guard let data = ctx.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side)
        return (0..<(side * side)).map { Double(pixels[$0]) }
    }

    private static let roundingStep = 1e-6

    private static let cosines: [[Double]] = (0..<block).map { u in
        (0..<side).map { x in cos(Double(2 * x + 1) * Double(u) * .pi / Double(2 * side)) }
    }

    /// The `block`×`block` lowest DCT-II coefficients (row-major, DC first), computed separably.
    private static func lowFrequencies(_ gray: [Double]) -> [Double] {
        var rows = [Double](repeating: 0, count: side * block)          // rows[y * block + u]
        for y in 0..<side {
            for u in 0..<block {
                var sum = 0.0
                for x in 0..<side { sum += gray[y * side + x] * cosines[u][x] }
                rows[y * block + u] = sum
            }
        }
        var out = [Double](repeating: 0, count: block * block)        // out[v * block + u]
        for v in 0..<block {
            for u in 0..<block {
                var sum = 0.0
                for y in 0..<side { sum += rows[y * block + u] * cosines[v][y] }
                // Rounded so floating-point dust on a flat picture cannot pass for detail.
                out[v * block + u] = (sum / roundingStep).rounded() * roundingStep
            }
        }
        return out
    }
}
