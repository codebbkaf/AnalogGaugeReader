import CoreGraphics
import Foundation
import ImageIO

/// Decodes photo files so that the pixels themselves are upright, as `GaugeImage` and
/// `GaugeReadingPipeline` expect.
public enum UprightImage {
    public enum DecodingError: Error, Equatable, Sendable {
        /// The data is not a supported image, or too little of it is intact.
        case unreadableImage
    }

    /// Large photos are reduced to this, because the model needs most of the memory.
    public static let defaultMaxSide = 3072

    /// Applies the EXIF orientation to the pixels. Images are never enlarged.
    ///
    /// A file whose end is missing may still decode, with the missing part blank: ImageIO
    /// reports such files as complete, so this cannot tell.
    /// - Parameter maxSide: Upper limit for the longer side, in pixels.
    public static func decode(_ data: Data, maxSide: Int = defaultMaxSide) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw DecodingError.unreadableImage
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source, index, options as CFDictionary)
        else { throw DecodingError.unreadableImage }
        return image
    }
}
