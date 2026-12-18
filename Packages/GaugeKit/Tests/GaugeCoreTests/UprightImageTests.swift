import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import GaugeCore

@Suite struct UprightImageTests {
    /// Colours of the stored corners: top left R, top right G, bottom left B, bottom right W.
    /// Each case lists the corners as they must appear, in that same order.
    @Test(arguments: [
        (1, "RGBW"), (2, "GRWB"), (3, "WBGR"), (4, "BWRG"),
        (5, "RBGW"), (6, "BRWG"), (7, "WGBR"), (8, "GWRB"),
    ])
    func appliesOrientationToPixels(orientation: Int, corners: String) throws {
        let data = try encoded(width: 120, height: 80, orientation: orientation)
        let image = try UprightImage.decode(data)
        let isSideways = orientation >= 5
        #expect(image.width == (isSideways ? 80 : 120))
        #expect(image.height == (isSideways ? 120 : 80))
        #expect(try cornerColors(of: image) == corners)
    }

    @Test func treatsMissingOrientationAsUpright() throws {
        let image = try UprightImage.decode(encoded(width: 120, height: 80, orientation: nil))
        #expect(try cornerColors(of: image) == "RGBW")
    }

    @Test func limitsTheLongerSideOnly() throws {
        let data = try encoded(width: 400, height: 200, orientation: 6)
        let reduced = try UprightImage.decode(data, maxSide: 100)
        #expect((reduced.width, reduced.height) == (50, 100))
        #expect(try cornerColors(of: reduced) == "BRWG")
        let untouched = try UprightImage.decode(data, maxSide: 4000)
        #expect((untouched.width, untouched.height) == (200, 400))
    }

    @Test func rejectsDataThatIsNotAnImage() {
        for data in [Data(), Data("not an image".utf8), Data(repeating: 0xFF, count: 5000)] {
            #expect(throws: UprightImage.DecodingError.unreadableImage) {
                try UprightImage.decode(data)
            }
        }
    }

    @Test(arguments: ["public.png", "public.jpeg"])
    func rejectsFilesWithoutPictureData(type: String) throws {
        let data = try encoded(width: 400, height: 300, orientation: 1, type: type)
        #expect(throws: UprightImage.DecodingError.unreadableImage) {
            try UprightImage.decode(data.prefix(data.count / 20))
        }
    }

    private func encoded(
        width: Int, height: Int, orientation: Int?, type: String = "public.jpeg"
    ) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // The context's origin is at the bottom left.
        let (w, h) = (CGFloat(width) / 2, CGFloat(height) / 2)
        for (x, y, red, green, blue) in [
            (0, h, 1, 0, 0), (w, h, 0, 1, 0), (0, 0, 0, 0, 1), (w, 0, 1, 1, 1),
        ] as [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] {
            context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
            context.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        let properties = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
        let image = try #require(context.makeImage())
        CGImageDestinationAddImage(destination, image, properties)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func cornerColors(of image: CGImage) throws -> String {
        let pixels = try #require(GaugeImage(image))
        let (left, right) = (pixels.width / 4, pixels.width * 3 / 4)
        let (top, bottom) = (pixels.height / 4, pixels.height * 3 / 4)
        return [(left, top), (right, top), (left, bottom), (right, bottom)].map { x, y in
            let offset = (y * pixels.width + x) * 4
            let isOn = pixels.pixels[offset..<offset + 3].map { $0 > 127 }
            switch isOn {
            case [true, false, false]: return "R"
            case [false, true, false]: return "G"
            case [false, false, true]: return "B"
            case [true, true, true]: return "W"
            default: return "?"
            }
        }.joined()
    }
}
