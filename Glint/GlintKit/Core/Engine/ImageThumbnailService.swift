// GlintCore engine · ImageThumbnailService: the live ImageThumbnailing. Reads the picture through its parent's fd
// with O_NOFOLLOW, only while it is still the regular, materialized file the scan fingerprinted (ClutterContent), so
// an iCloud placeholder is never downloaded and a file swapped since the scan is never shown; then ImageIO makes the
// thumbnail with the EXIF orientation applied, as ImageFingerprint does.
import CoreGraphics
import Foundation
import ImageIO

public struct ImageThumbnailService: ImageThumbnailing {
    /// Pictures larger than this are not read for a thumbnail (the row keeps its placeholder).
    public static let maxFileBytes: Int64 = 256 * 1024 * 1024

    public init() {}

    @concurrent
    public func thumbnail(for candidate: Candidate, maxPixelSize: Int) async -> ImageThumbnail? {
        guard maxPixelSize > 0, candidate.cloud != .dataless, !Task.isCancelled else { return nil }
        let print = candidate.fingerprint
        guard let data = ClutterContent.data(ofScanned: candidate.path, fsid: print.fsid, inode: print.inode,
                                             mtimeNanoseconds: print.mtimeNanoseconds, maxBytes: Self.maxFileBytes)
        else { return nil }
        return Self.thumbnail(imageData: data, maxPixelSize: maxPixelSize)
    }

    /// The oriented thumbnail of encoded image data; nil when ImageIO cannot decode it.
    static func thumbnail(imageData: Data, maxPixelSize: Int) -> ImageThumbnail? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(imageData as CFData, sourceOptions),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return ImageThumbnail(image: image)
    }
}
