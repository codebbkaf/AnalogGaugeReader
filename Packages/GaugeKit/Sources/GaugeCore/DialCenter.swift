import CoreGraphics
import Foundation

/// Finds the centre of a dial from its round edges, for dials whose numbers are not printed on an
/// exact circle.
enum DialCenter {
    /// Above this, the numbers do not lie well on a circle and their centre may be wrong.
    private static let maximumDeviation = 0.02
    /// How much the best centre must stand out from its surroundings.
    private static let minimumProminence = 3.0

    /// - Returns: A better centre than the scale's own, in pixels, or `nil` if the scale's own is
    ///   good enough or the edges show no clear centre.
    static func find(
        in image: CGImage, near scale: CircularScale
    ) -> (x: Double, y: Double)? {
        guard scale.deviation > maximumDeviation else { return nil }
        let reduction = 256 / Double(max(image.width, image.height))
        let width = max(3, Int(Double(image.width) * reduction))
        let height = max(3, Int(Double(image.height) * reduction))
        var pixels = [UInt8](repeating: 0, count: width * height)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        let radius = scale.radius * reduction
        let reach = Int(0.4 * radius)
        guard isDrawn, reach > 1 else { return nil }
        let (x0, y0) = (scale.x * reduction, scale.y * reduction)

        // The normal of every round edge passes through the centre, so let each edge pixel
        // outside the numbers vote for all points on its normal.
        let side = 2 * reach + 1
        var votes = [Int](repeating: 0, count: side * side)
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let distance = hypot(Double(x) - x0, Double(y) - y0) / radius
                guard distance > 1.15, distance < 2.6 else { continue }
                func pixel(_ dx: Int, _ dy: Int) -> Double {
                    Double(pixels[(y + dy) * width + x + dx])
                }
                let gradientX = pixel(1, -1) + 2 * pixel(1, 0) + pixel(1, 1)
                    - pixel(-1, -1) - 2 * pixel(-1, 0) - pixel(-1, 1)
                let gradientY = pixel(-1, 1) + 2 * pixel(0, 1) + pixel(1, 1)
                    - pixel(-1, -1) - 2 * pixel(0, -1) - pixel(1, -1)
                let strength = hypot(gradientX, gradientY)
                guard strength > 60 else { continue }
                let (dx, dy) = (gradientX / strength, gradientY / strength)
                let nearest = (x0 - Double(x)) * dx + (y0 - Double(y)) * dy
                for step in -reach...reach {
                    let along = nearest + Double(step)
                    let column = Int((Double(x) + along * dx - x0).rounded()) + reach
                    let row = Int((Double(y) + along * dy - y0).rounded()) + reach
                    if (0..<side).contains(column), (0..<side).contains(row) {
                        votes[row * side + column] += 1
                    }
                }
            }
        }

        var best = (votes: 0, column: 0, row: 0)
        for row in 1..<(side - 1) {
            for column in 1..<(side - 1) {
                var sum = 0
                for dy in -1...1 {
                    for dx in -1...1 { sum += votes[(row + dy) * side + column + dx] }
                }
                if sum > best.votes { best = (sum, column, row) }
            }
        }
        let average = 9 * Double(votes.reduce(0, +)) / Double(votes.count)
        guard average > 0, Double(best.votes) > minimumProminence * average else { return nil }
        return (
            (Double(best.column - reach) + x0) / reduction,
            (Double(best.row - reach) + y0) / reduction)
    }
}
