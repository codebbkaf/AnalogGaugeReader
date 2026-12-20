import CoreGraphics
import Foundation
import Vision

/// A piece of text found in an image. Positions are in pixels, with the origin at the top left.
struct PrintedText: Sendable, Hashable {
    var text: String
    var x: Double
    var y: Double
}

/// Finds printed text with Apple's Vision framework, on the device.
public enum TextFinder {
    /// Makes the first real search fast. The very first use after installing an app can take
    /// many seconds, because the system prepares the recognition model for the device.
    @concurrent public static func warmUp() async {
        let context = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        guard let image = context?.makeImage() else { return }
        _ = try? words(in: image, side: 64)
    }

    /// Small print is found more often in an enlarged image, and different sizes miss different
    /// numbers. Longest side in pixels.
    static let imageSides = [1024, 1600]

    /// Every word in the image, possibly several times with slightly different positions.
    static func words(in image: CGImage) async throws -> [PrintedText] {
        try await withThrowingTaskGroup(of: [PrintedText].self) { group in
            for side in imageSides {
                group.addTask {
                    try Task.checkCancellation()
                    return try words(in: image, side: side)
                }
            }
            return try await group.reduce(into: []) { $0 += $1 }
        }
    }

    private static func words(in image: CGImage, side: Int) throws -> [PrintedText] {
        let scale = Double(side) / Double(max(image.width, image.height))
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw GaugeReadingError.unreadableImage }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { throw GaugeReadingError.unreadableImage }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.minimumTextHeight = 0.015
        try VNImageRequestHandler(cgImage: scaled).perform([request])

        return (request.results ?? []).flatMap { observation -> [PrintedText] in
            guard let candidate = observation.topCandidates(1).first else { return [] }
            return candidate.string.split(separator: " ").map { word in
                // Neighbouring numbers can come as one line, so each word needs its own box.
                let range = word.startIndex..<word.endIndex
                let box = (try? candidate.boundingBox(for: range))?.boundingBox
                    ?? observation.boundingBox
                return PrintedText(
                    text: String(word), x: box.midX * Double(image.width),
                    y: (1 - box.midY) * Double(image.height))
            }
        }
    }
}

extension PrintedText {
    /// What this word can mean if it is nothing but a number and stray tick marks. With a dash in
    /// front there are two possibilities, a sign or a tick mark; the place on the dial decides.
    var numbers: [Double] {
        let similar: [Character: Character] = [
            "O": "0", "o": "0", "О": "0", "З": "3", "l": "1", "I": "1", "−": "-", "–": "-", ",": ".",
        ]
        guard text.contains(where: \.isNumber) else { return [] }
        let cleaned = String(text.map { similar[$0] ?? $0 })
        let digits = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-_=•·°*'\"’|~:;.—"))
        guard digits.wholeMatch(of: /[0-9]{1,5}(\.[0-9]{1,3})?/) != nil,
              let value = Double(digits) else { return [] }
        let hasDash = cleaned.prefix { !$0.isNumber }.contains { "-~—".contains($0) }
        return hasDash && value != 0 ? [value, -value] : [value]
    }
}
