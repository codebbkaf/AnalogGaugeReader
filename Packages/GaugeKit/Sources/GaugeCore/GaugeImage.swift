import CoreGraphics

/// An upright image as raw pixels.
public struct GaugeImage: Sendable {
    public let width: Int
    public let height: Int
    /// RGBA, 8 bits per channel, top row first, without row padding. Alpha is ignored.
    public let pixels: [UInt8]

    /// Returns `nil` when the size is not positive or does not match the pixel count.
    public init?(width: Int, height: Int, pixels: [UInt8]) {
        guard width > 0, height > 0, pixels.count == width * height * 4 else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Converts to sRGB. `CGImage` carries no orientation, so rotate photos upright first.
    public init?(_ image: CGImage) {
        let (width, height) = (image.width, image.height)
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        self.init(width: width, height: height, pixels: pixels)
    }
}
