import CoreGraphics
import Foundation
import GaugeCore
import ImageIO

/// A synthetic gauge image together with its correct answers.
public struct GaugeFixture: Sendable {
    public let parameters: GaugeParameters
    /// RGBA, 8 bits per channel, sRGB, opaque, top row first, without row padding.
    public let pixels: [UInt8]

    public init(_ parameters: GaugeParameters) {
        self.parameters = parameters
        pixels = GaugeRenderer(parameters).render()
    }

    public var width: Int { parameters.width }
    public var height: Int { parameters.height }
    /// Correct centre, radius, unit and scale marks.
    public var calibration: GaugeCalibration { parameters.calibration }
    /// Correct needle direction, or `nil` when there is no needle.
    public var needleAngle: Double? { parameters.needleAngle }
    /// Correct reading, or `nil` when there is no needle.
    public var reading: GaugeReading? { parameters.reading }

    public var cgImage: CGImage {
        CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: GaugeRenderer.colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: GaugeRenderer.bitmapInfo),
            provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent)!
    }

    public func writePNG(to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, "public.png" as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
