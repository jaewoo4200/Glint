// GlintCore model · ImageThumbnails: small pictures of the images a clutter scan listed (the similar-images review).
import CoreGraphics
import Foundation

/// A decoded thumbnail, EXIF orientation applied. `CGImage` is immutable once made, so the wrapper may cross actors.
public struct ImageThumbnail: @unchecked Sendable {
    public let image: CGImage

    public init(image: CGImage) {
        self.image = image
    }

    public var pixelWidth: Int { image.width }
    public var pixelHeight: Int { image.height }
}

/// Thumbnails for review rows. Reads only the file the scan saw (same volume, inode and modification time), never
/// follows a symbolic link and never downloads an iCloud placeholder (a dataless file has no thumbnail).
public protocol ImageThumbnailing: Sendable {
    /// nil when the file is gone, changed since the scan, dataless, too large to read or not a picture ImageIO decodes.
    /// The longer side of the result is at most `maxPixelSize`.
    func thumbnail(for candidate: Candidate, maxPixelSize: Int) async -> ImageThumbnail?
}
