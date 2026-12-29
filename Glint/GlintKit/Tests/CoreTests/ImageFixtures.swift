import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Deterministic test pictures drawn with Core Graphics: a scene (shapes over a gradient) plus faint pixel noise,
/// so PNG and JPEG files come out at realistic sizes while the low frequencies (what the perceptual hash sees) stay
/// those of the scene.
enum ImageFixtures {
    enum Scene { case circles, stripes, blocks }

    struct RenderError: Error {}

    static func render(_ scene: Scene, width: Int, height: Int, noiseSeed: UInt64 = 1) throws -> CGImage {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw RenderError() }
        let w = CGFloat(width), h = CGFloat(height)
        drawBackground(ctx, width: w, height: h)
        switch scene {
        case .circles:
            ctx.setFillColor(CGColor(gray: 0.95, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: 0.05 * w, y: 0.15 * h, width: 0.5 * w, height: 0.5 * w))
            ctx.setFillColor(CGColor(gray: 0.05, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: 0.6 * w, y: 0.55 * h, width: 0.3 * w, height: 0.3 * w))
        case .stripes:
            for index in 0..<6 where index % 2 == 0 {
                ctx.setFillColor(CGColor(gray: 0.9, alpha: 1))
                ctx.fill(CGRect(x: CGFloat(index) * w / 6, y: 0, width: w / 6, height: h))
            }
        case .blocks:
            for row in 0..<3 {
                for column in 0..<3 where (row + column) % 2 == 0 {
                    ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
                    ctx.fill(CGRect(x: CGFloat(column) * w / 3, y: CGFloat(row) * h / 3, width: w / 3, height: h / 3))
                }
            }
        }
        addNoise(ctx, width: width, height: height, seed: noiseSeed)
        guard let image = ctx.makeImage() else { throw RenderError() }
        return image
    }

    /// The display image `image`, stored rotated 90° counter-clockwise: shown upright with EXIF orientation 6.
    static func storedForOrientation6(_ image: CGImage) throws -> CGImage {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: h * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw RenderError() }
        ctx.translateBy(x: CGFloat(h), y: 0)
        ctx.rotate(by: .pi / 2)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let stored = ctx.makeImage() else { throw RenderError() }
        return stored
    }

    @discardableResult
    static func write(_ image: CGImage, to url: URL, type: UTType = .png, orientation: Int? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw RenderError() }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw RenderError() }
        return url
    }

    private static func drawBackground(_ ctx: CGContext, width: CGFloat, height: CGFloat) {
        let colors = [CGColor(gray: 0.25, alpha: 1), CGColor(gray: 0.7, alpha: 1)] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors, locations: [0, 1])
        else { return }
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
    }

    /// ±6 levels of LCG noise on every channel: invisible to the hash, enough to keep PNGs from compressing to nothing.
    private static func addNoise(_ ctx: CGContext, width: Int, height: Int, seed: UInt64) {
        guard let data = ctx.data else { return }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var state = seed &* 6_364_136_223_846_793_005 &+ 1
        for index in 0..<(width * height * 4) where index % 4 != 3 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let delta = Int((state >> 33) % 13) - 6
            bytes[index] = UInt8(clamping: Int(bytes[index]) + delta)
        }
    }
}
