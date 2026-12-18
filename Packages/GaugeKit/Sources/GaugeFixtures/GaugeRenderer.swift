import Accelerate
import CoreGraphics
import CoreText
import Foundation
import GaugeCore

struct GaugeRenderer {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue

    private let parameters: GaugeParameters
    /// Dial centre and radius in pixels, with CoreGraphics' origin at the bottom left.
    private let center: CGPoint
    private let radius: Double

    init(_ parameters: GaugeParameters) {
        self.parameters = parameters
        center = CGPoint(
            x: parameters.center.x * Double(parameters.width),
            y: (1 - parameters.center.y) * Double(parameters.height))
        radius = parameters.radius * Double(parameters.width)
    }

    /// Draws the gauge, then degrades it in the order a camera does: optics, exposure, sensor.
    func render() -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: parameters.width * parameters.height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: parameters.width, height: parameters.height,
                bitsPerComponent: 8, bytesPerRow: parameters.width * 4,
                space: Self.colorSpace, bitmapInfo: Self.bitmapInfo)!
            draw(in: context)
        }
        blur(&pixels)
        applyBrightnessAndNoise(&pixels)
        return pixels
    }

    // MARK: Drawing

    private var ink: GaugeColor { parameters.isDark ? .white : .black }

    private func draw(in context: CGContext) {
        context.setFillColor(gray(parameters.background))
        context.fill(CGRect(x: 0, y: 0, width: parameters.width, height: parameters.height))
        fillCircle(1.08, gray(0.25), in: context)
        fillCircle(1.04, gray(0.7), in: context)
        fillCircle(1, gray(parameters.isDark ? 0.12 : 0.94), in: context)
        drawScale(in: context)
        drawNeedle(in: context)
    }

    private func drawScale(in context: CGContext) {
        let scale = parameters.scale
        context.setStrokeColor(color(ink))
        let tickCount = scale.majorDivisions * scale.minorDivisions
        for index in 0...tickCount {
            let angle = parameters.startAngle
                + parameters.sweep * Double(index) / Double(tickCount)
            let isMajor = index % scale.minorDivisions == 0
            context.setLineWidth(radius * (isMajor ? 0.018 : 0.008))
            context.move(to: point(angle: angle, distance: isMajor ? 0.82 : 0.87))
            context.addLine(to: point(angle: angle, distance: 0.93))
            context.strokePath()
        }

        let marks = parameters.marks
        let decimals = (0...3).first { digits in
            let factor = pow(10, Double(digits))
            return marks.allSatisfy { abs(($0.value * factor).rounded() - $0.value * factor) < 1e-6 }
        } ?? 3
        for mark in marks {
            let label = String(format: "%.\(decimals)f", mark.value)
            drawText(label, at: point(angle: mark.angle, distance: 0.68), size: 0.13, in: context)
        }
        drawText(scale.unit, at: point(angle: 180, distance: 0.4), size: 0.15, in: context)
    }

    private func drawNeedle(in context: CGContext) {
        guard let angle = parameters.needleAngle else { return }
        let halfWidth = parameters.needleWidth / 2
        context.setFillColor(color(parameters.needleColor))
        fillPolygon([(-halfWidth, 0), (-halfWidth * 0.3, 0.8), (halfWidth * 0.3, 0.8), (halfWidth, 0)],
                    angle: angle, in: context)
        if parameters.needleTail > 0 {
            let tail = -parameters.needleTail
            fillPolygon([(-halfWidth, 0), (-halfWidth * 1.5, tail), (halfWidth * 1.5, tail), (halfWidth, 0)],
                        angle: angle, in: context)
        }
        fillCircle(0.07, color(parameters.needleColor), in: context)
        fillCircle(0.03, gray(0.5), in: context)
    }

    /// Fills a polygon given as `(across, along)` the needle, in dial radii.
    private func fillPolygon(
        _ corners: [(across: Double, along: Double)], angle: Double, in context: CGContext
    ) {
        let radians = angle * .pi / 180
        context.addLines(between: corners.map { corner in
            CGPoint(
                x: center.x + radius * (corner.along * sin(radians) + corner.across * cos(radians)),
                y: center.y + radius * (corner.along * cos(radians) - corner.across * sin(radians)))
        })
        context.closePath()
        context.fillPath()
    }

    private func fillCircle(_ size: Double, _ color: CGColor, in context: CGContext) {
        let r = radius * size
        context.setFillColor(color)
        context.fillEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
    }

    private func drawText(_ text: String, at position: CGPoint, size: Double, in context: CGContext) {
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, radius * size, nil),
            kCTForegroundColorAttributeName: color(ink),
        ]
        let line = CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)!)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.textPosition = CGPoint(x: position.x - bounds.midX, y: position.y - bounds.midY)
        CTLineDraw(line, context)
    }

    /// `distance` is in dial radii; `angle` uses the `GaugeAngle` convention.
    private func point(angle: Double, distance: Double) -> CGPoint {
        let radians = angle * .pi / 180
        return CGPoint(
            x: center.x + radius * distance * sin(radians),
            y: center.y + radius * distance * cos(radians))
    }

    private func gray(_ level: Double) -> CGColor {
        color(GaugeColor(red: level, green: level, blue: level))
    }

    private func color(_ color: GaugeColor) -> CGColor {
        CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
    }

    // MARK: Degradation

    private func blur(_ pixels: inout [UInt8]) {
        guard parameters.blur > 0 else { return }
        let reach = max(1, Int((parameters.blur * 3).rounded(.up)))
        let weights = (-reach...reach).map { exp(-pow(Double($0) / parameters.blur, 2) / 2) }
        let total = weights.reduce(0, +)
        var kernel = weights.map { Int16(($0 / total * 4096).rounded()) }
        // Make rounding errors cancel, so that flat areas keep their brightness.
        kernel[reach] += 4096 - kernel.reduce(0, +)

        convolve(&pixels, kernel, height: 1, width: UInt32(kernel.count))
        convolve(&pixels, kernel, height: UInt32(kernel.count), width: 1)
    }

    private func convolve(_ pixels: inout [UInt8], _ kernel: [Int16], height: UInt32, width: UInt32) {
        var result = [UInt8](repeating: 0, count: pixels.count)
        let error = pixels.withUnsafeMutableBytes { source in
            result.withUnsafeMutableBytes { destination in
                func image(_ buffer: UnsafeMutableRawBufferPointer) -> vImage_Buffer {
                    vImage_Buffer(
                        data: buffer.baseAddress, height: vImagePixelCount(parameters.height),
                        width: vImagePixelCount(parameters.width), rowBytes: parameters.width * 4)
                }
                var input = image(source)
                var output = image(destination)
                return vImageConvolve_ARGB8888(
                    &input, &output, nil, 0, 0, kernel, height, width, 4096, nil,
                    vImage_Flags(kvImageEdgeExtend))
            }
        }
        precondition(error == kvImageNoError, "vImage convolution failed: \(error)")
        pixels = result
    }

    private func applyBrightnessAndNoise(_ pixels: inout [UInt8]) {
        guard parameters.brightness != 1 || parameters.noise > 0 else { return }
        let exposed = (0...255).map { Int((Double($0) * parameters.brightness).rounded()) }
        var generator = SeededGenerator(seed: parameters.seed)
        // Looking normal deviates up in a table keeps unoptimized test builds fast.
        let deviates = (0..<4096).map { _ -> Int in
            let u = Double.random(in: Double.leastNonzeroMagnitude..<1, using: &generator)
            let v = Double.random(in: 0..<1, using: &generator)
            return Int((sqrt(-2 * log(u)) * cos(2 * .pi * v) * parameters.noise * 255).rounded())
        }
        pixels.withUnsafeMutableBufferPointer { buffer in
            for pixel in stride(from: 0, to: buffer.count, by: 4) {
                var bits = generator.next()
                for channel in pixel..<pixel + 3 {
                    let value = exposed[Int(buffer[channel])] + deviates[Int(bits & 4095)]
                    buffer[channel] = UInt8(max(0, min(255, value)))
                    bits >>= 12
                }
            }
        }
    }
}
