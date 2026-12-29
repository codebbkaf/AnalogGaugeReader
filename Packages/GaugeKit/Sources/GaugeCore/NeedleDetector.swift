import Foundation

public struct NeedleDetection: Codable, Sendable, Hashable {
    /// Direction the needle points in, in `[0, 360)`, using the `GaugeAngle` convention.
    ///
    /// This is the direction of the needle itself. When the given centre is slightly off, it
    /// differs from the angle at which the tip is seen from that centre.
    public var angle: Double
    /// `0...1`; below 0.5 there is no clear needle.
    public var confidence: Double
    /// Where a model saw the needle's pivot, which need not be the centre it was given.
    /// `nil` if the finder does not locate it.
    public var pivot: NormalizedPoint?
    /// Where a model saw the needle's tip. `nil` if the finder does not locate it.
    public var tip: NormalizedPoint?
    /// Points on the scale arc at 0, 25, 50, 75 and 100% of the scale, lowest value first.
    /// `nil` if the finder does not locate them or was unsure of any.
    public var scalePoints: [NormalizedPoint]?

    public init(
        angle: Double, confidence: Double, pivot: NormalizedPoint? = nil,
        tip: NormalizedPoint? = nil, scalePoints: [NormalizedPoint]? = nil
    ) {
        self.angle = angle
        self.confidence = confidence
        self.pivot = pivot
        self.tip = tip
        self.scalePoints = scalePoints
    }
}

/// Finds the needle of a dial whose position is known.
///
/// A needle is a thin stripe, of any colour, that differs from the dial on *both* sides and runs
/// outwards from the hub without a break. Comparing with both sides ignores shading across the
/// dial; the unbroken run rejects printed text; and its length tells the tip from the tail.
public struct NeedleDetector: Sendable {
    public init() {}

    /// - Parameters:
    ///   - center: Dial centre. Errors of a few percent of the radius are tolerated.
    ///   - radius: Dial radius as a fraction of the image width, as in `GaugeCalibration`.
    /// - Returns: `nil` when nothing looks like a needle or the dial position is unusable.
    public func detect(
        in image: GaugeImage, center: NormalizedPoint, radius: Double
    ) -> NeedleDetection? {
        let needle = search(image, center: center, radius: radius)
        guard let needle, needle.confidence < ReadingThresholds.minimumNeedle else { return needle }
        // A number under the needle interrupts it. Looking a little further out helps then, and
        // finding the same direction again makes a mistake unlikely.
        guard let wider = search(image, center: center, radius: 1.2 * radius),
              wider.confidence > needle.confidence,
              abs((wider.angle - needle.angle).remainder(dividingBy: 360)) < 2
        else { return needle }
        return wider
    }

    private func search(
        _ image: GaugeImage, center: NormalizedPoint, radius: Double
    ) -> NeedleDetection? {
        guard let dial = DialPatch(image, center: center, radius: radius) else { return nil }

        let candidates = (0..<360).map { bestLine(degrees: Double($0), in: dial) }
        guard let best = Self.strongest(candidates), best.run > 0.1 else { return nil }

        // The best line in a clearly different direction: usually the tail, or nothing.
        let rival = candidates
            .filter { abs(($0.degrees - best.degrees).remainder(dividingBy: 360)) > 25 }
            .map(\.run).max() ?? 0
        // A lone tail or a piece of text has a run of about 0.3; a needle has over 0.5.
        let lengthScore = min(1, max(0, (best.run - 0.3) / 0.3))
        let uniqueness = min(1, max(0, (best.run - rival) / (0.3 * best.run)))

        var line = best
        for _ in 0..<2 { line = refined(line, in: dial) }
        // The fit only polishes the search result. If it wandered off, it followed printed text.
        let isConsistent = abs(line.degrees - best.degrees) < 10 && abs(line.offset) < 0.12
        return NeedleDetection(
            angle: GaugeAngle.normalized(isConsistent ? line.degrees : best.degrees),
            confidence: lengthScore * uniqueness * (isConsistent ? 1 : 0.4))
    }

    // MARK: Search. All lengths are in dial radii.

    /// A line that starts near the centre.
    private struct Line {
        var degrees: Double
        /// How far the line passes to the right of the centre, looking along it.
        var offset: Double
        /// Length of the unbroken stripe, as a fraction of `distances`.
        var run: Double
        /// Total contrast along the line.
        var contrast: Float
    }

    /// Several lines inside a broad or blurred needle have almost equal runs. Of those, the one
    /// with the most contrast is nearest the middle.
    private static func strongest(_ lines: [Line]) -> Line? {
        let longest = lines.map(\.run).max() ?? 0
        return lines.filter { $0.run >= 0.9 * longest }.max { $0.contrast < $1.contrast }
    }

    /// Starts outside the hub and ends inside the ring of tick marks.
    private static let distances = Array(stride(from: 0.18, through: 0.8, by: 0.01))
    /// Distance from the needle's axis at which the dial beside it is sampled.
    private static let flank = 9
    private static let maximumOffset = 4
    /// Spacing of samples across the line.
    private static let step = 0.01

    private func bestLine(degrees: Double, in dial: DialPatch) -> Line {
        let reach = Self.maximumOffset + Self.flank
        var sums = [Double](repeating: 0, count: 2 * Self.maximumOffset + 1)
        var longest = sums
        var contrasts = [Float](repeating: 0, count: sums.count)
        let axis = Axis(degrees: degrees)
        for distance in Self.distances {
            let row = (-reach...reach).map {
                dial.color(at: axis, along: distance, across: Double($0) * Self.step)
            }
            for index in sums.indices {
                let color = row[index + Self.flank]
                let left = color - row[index]
                let right = color - row[index + 2 * Self.flank]
                // Differing from both sides in opposite ways is a slope, not a stripe.
                let contrast = dot(left, right) > 0
                    ? min(dot(left, left), dot(right, right)).squareRoot() : 0
                contrasts[index] += contrast
                let support = min(1, max(0, (contrast / dial.noise - 1) / 2))
                // Gaps cost as much as the stripe earns, so a run cannot jump over them.
                sums[index] += Double(2 * support - 1)
                longest[index] = max(longest[index], sums[index])
            }
        }
        return Self.strongest(longest.indices.map { index in
            Line(
                degrees: degrees, offset: Double(index - Self.maximumOffset) * Self.step,
                run: longest[index] / Double(Self.distances.count), contrast: contrasts[index])
        })!
    }

    // MARK: Refinement

    /// Fits a line through the midpoints between the needle's two edges.
    private func refined(_ line: Line, in dial: DialPatch) -> Line {
        let axis = Axis(degrees: line.degrees)
        let half = 24
        let step = Self.step / 2
        let flank = 2 * Self.flank
        let rows = Self.distances.map { distance in
            (-half...half).map {
                dial.color(at: axis, along: distance, across: line.offset + Double($0) * step)
            }
        }
        // How the needle's colour differs from the dial's, whatever the colours are.
        var difference = SIMD3<Float>()
        for row in rows {
            difference += row[half] - (row[half - flank] + row[half + flank]) / 2
        }
        let length = dot(difference, difference).squareRoot()
        guard length > 0 else { return line }
        difference /= length

        var points: [(along: Double, across: Double)] = []
        for (distance, row) in zip(Self.distances, rows) {
            let before = dot(row[half - flank], difference)
            let after = dot(row[half + flank], difference)
            let levels = row.indices.map { index in
                let position = Float(index - half + flank) / Float(2 * flank)
                return dot(row[index], difference) - before - (after - before) * position
            }
            let peak = (half - 5...half + 5).max { levels[$0] < levels[$1] }!
            guard levels[peak] > 2 * dial.noise else { continue }

            /// Position at which the level falls to half the peak, walking one way.
            func edge(_ direction: Int) -> Double? {
                let target = levels[peak] / 2
                var index = peak
                while abs(index + direction - half) <= flank {
                    let next = levels[index + direction]
                    if next < target {
                        let fraction = Double((levels[index] - target) / (levels[index] - next))
                        return Double(index - half) + Double(direction) * fraction
                    }
                    index += direction
                }
                return nil
            }
            guard let left = edge(-1), let right = edge(1) else { continue }
            points.append((distance, (left + right) / 2 * step))
        }

        // Text touching the needle shifts some midpoints; drop them and fit again.
        guard var fit = Self.fit(points) else { return line }
        for _ in 0..<3 {
            let residuals = points.map { abs($0.across - fit.intercept - fit.slope * $0.along) }
            let limit = max(0.003, 2.5 * residuals.sorted()[residuals.count / 2])
            let kept = zip(points, residuals).filter { $0.1 <= limit }.map(\.0)
            guard let next = Self.fit(kept) else { break }
            fit = next
        }
        var result = line
        result.degrees += atan(fit.slope) * 180 / .pi
        result.offset += fit.intercept
        return result
    }

    /// Least squares; `nil` when there are too few points to define a direction.
    private static func fit(
        _ points: [(along: Double, across: Double)]
    ) -> (intercept: Double, slope: Double)? {
        guard points.count >= 10 else { return nil }
        let count = Double(points.count)
        let meanAlong = points.reduce(0) { $0 + $1.along } / count
        let meanAcross = points.reduce(0) { $0 + $1.across } / count
        var (covariance, variance) = (0.0, 0.0)
        for point in points {
            covariance += (point.along - meanAlong) * (point.across - meanAcross)
            variance += (point.along - meanAlong) * (point.along - meanAlong)
        }
        let slope = covariance / variance
        return (meanAcross - slope * meanAlong, slope)
    }
}

extension NeedleDetector {
    /// Between a quarter and two thirds of the radius most dials have neither numbers nor
    /// ticks, and the coloured flags that mark limits are further out.
    private static let outerDistances = Array(stride(from: 0.25, through: 0.68, by: 0.01))

    /// Checks another finder's direction against the strongest thin stripe that points from the
    /// pivot into the scale. Unlike `detect`, the stripe need not start at the hub: some needles,
    /// such as the thin pointer of a differential pressure gauge whose pivot is hidden, show
    /// clearly only near the scale. Long straight edges elsewhere on the dial are not looked at.
    ///
    /// - Parameters:
    ///   - center: The needle's pivot.
    ///   - radius: Dial radius around the pivot, as a fraction of the image width.
    ///   - sweep: Where the scale is: the angle of its lowest mark and the degrees clockwise to
    ///     its highest.
    ///   - margin: Degrees beyond both ends that are searched too, for numbers that were not read.
    ///   - expected: The direction the other finder gave.
    /// - Returns: Where the stripe's outer end is seen from the pivot, or `nil` if a stripe far from the expected
    ///   direction is not clearly better or no stripe stands out.
    func outerNeedle(
        in image: GaugeImage, center: NormalizedPoint, radius: Double,
        sweep: (start: Double, length: Double), margin: Double, unlessNear expected: Double
    ) -> NeedleDetection? {
        guard let dial = DialPatch(image, center: center, radius: radius) else { return nil }
        let runs = stride(from: -margin, through: sweep.length + margin, by: 0.5).map {
            offset -> (Double, Double) in
            let found = outerRun(sweep.start + offset, in: dial)
            return (GaugeAngle.normalized(found.seen), found.run)
        }
        func apart(_ a: Double, _ b: Double) -> Double { abs((a - b).remainder(dividingBy: 360)) }
        guard let best = runs.max(by: { $0.1 < $1.1 }), best.1 > 0.3 else { return nil }
        // Outside the scale, the other finder is certainly wrong.
        let atExpected = runs.filter { apart($0.0, expected) <= 3 }.map(\.1).max() ?? 0
        // Near the expected direction the stripe is more exact than the model's tip.
        guard apart(best.0, expected) <= 12 || atExpected < 0.7 * best.1 else { return nil }

        let rival = runs.filter { apart($0.0, best.0) > 15 }.map(\.1).max() ?? 0
        let lengthScore = min(1, max(0, (best.1 - 0.2) / 0.3))
        let uniqueness = min(1, max(0, (best.1 - rival) / (0.3 * best.1)))
        return NeedleDetection(angle: best.0, confidence: max(0.1, lengthScore * uniqueness))
    }

    /// Longest stretch of stripe along a direction, gaps costing as much as the stripe earns,
    /// as a fraction of `outerDistances`, and the angle at which its outer end is seen from
    /// the pivot. That angle, not the stripe's own direction, matches the numbers' angles, which
    /// are seen from the same pivot with the same error.
    private func outerRun(_ degrees: Double, in dial: DialPatch) -> (run: Double, seen: Double) {
        let axis = Axis(degrees: degrees)
        let side = Double(Self.flank) * Self.step
        var best = (run: 0.0, seen: degrees)
        // Lines that miss the pivot by a little, since its position is not exact.
        for offset in -6...6 {
            let across = Double(offset) * Self.step
            var (current, longest, end) = (0.0, 0.0, Self.outerDistances[0])
            for distance in Self.outerDistances {
                let color = dial.color(at: axis, along: distance, across: across)
                let left = color - dial.color(at: axis, along: distance, across: across - side)
                let right = color - dial.color(at: axis, along: distance, across: across + side)
                let contrast = dot(left, right) > 0
                    ? min(dot(left, left), dot(right, right)).squareRoot() : 0
                let support = min(1, max(0, (contrast / dial.noise - 1) / 2))
                current = max(0, current + Double(2 * support - 1))
                if current > longest { (longest, end) = (current, distance) }
            }
            let run = longest / Double(Self.outerDistances.count)
            if run > best.run { best = (run, degrees + atan2(across, end) * 180 / .pi) }
        }
        return best
    }
}

/// Unit vector of a direction, in image axes (y down).
private struct Axis {
    let x, y: Double

    init(degrees: Double) {
        x = sin(degrees * .pi / 180)
        y = -cos(degrees * .pi / 180)
    }
}

private func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    a.x * b.x + a.y * b.y + a.z * b.z
}

/// The dial resampled to a fixed size, so that photo resolution affects neither the
/// thresholds nor the cost of the search.
private struct DialPatch {
    /// Cells per dial radius.
    private static let radius = 160
    private static let size = 2 * radius + 1

    private let colors: [SIMD3<Float>]
    /// Typical colour difference between nearby cells of plain dial.
    let noise: Float

    init?(_ image: GaugeImage, center: NormalizedPoint, radius: Double) {
        let pixelRadius = radius * Double(image.width)
        guard pixelRadius.isFinite, pixelRadius >= 20,
              radius <= 2, (0...1).contains(center.x), (0...1).contains(center.y)
        else { return nil }

        let resampled = Self.resample(image, center: center, pixelRadius: pixelRadius)
        colors = Self.smoothed(resampled)

        var differences: [Float] = []
        let reach = Self.radius * 8 / 10
        for y in stride(from: -reach, through: reach, by: 3) {
            for x in stride(from: -reach, through: reach, by: 3) where x * x + y * y < reach * reach {
                let index = (y + Self.radius) * Self.size + x + Self.radius
                let difference = colors[index] - colors[index + 4]
                differences.append(dot(difference, difference).squareRoot())
            }
        }
        differences.sort()
        // The floor keeps faint texture on a clean image from counting as contrast.
        noise = max(0.02, differences[differences.count / 2])
    }

    /// Bilinear colour at a position given in dial radii, relative to the centre.
    func color(at axis: Axis, along: Double, across: Double) -> SIMD3<Float> {
        let scale = Double(Self.radius)
        let x = (axis.x * along - axis.y * across + 1) * scale
        let y = (axis.y * along + axis.x * across + 1) * scale
        let (column, row) = (Int(x), Int(y))
        let (fx, fy) = (Float(x - Double(column)), Float(y - Double(row)))
        let index = row * Self.size + column
        let top = colors[index] * (1 - fx) + colors[index + 1] * fx
        let bottom = colors[index + Self.size] * (1 - fx) + colors[index + Self.size + 1] * fx
        return top * (1 - fy) + bottom * fy
    }

    /// Averages the pixels under each cell. Outside the image, the edge pixels are repeated.
    private static func resample(
        _ image: GaugeImage, center: NormalizedPoint, pixelRadius: Double
    ) -> [SIMD3<Float>] {
        let scale = pixelRadius / Double(radius)
        let samples = max(1, Int(scale.rounded(.up)))
        /// Pixel-index coordinate of each sample; pixel centres are at half coordinates.
        func coordinates(_ center: Double) -> [Double] {
            (0..<size * samples).map { index in
                let cell = (Double(index) + 0.5) / Double(samples) - 0.5 - Double(radius)
                return center + cell * scale - 0.5
            }
        }
        /// The two pixels around each sample and the weight of the second.
        func neighbours(_ coordinates: [Double], limit: Int) -> [(Int, Int, Float)] {
            coordinates.map { value in
                let clamped = min(max(value, 0), Double(limit - 1))
                let low = Int(clamped)
                return (low, min(low + 1, limit - 1), Float(clamped - Double(low)))
            }
        }
        let columns = neighbours(coordinates(center.x * Double(image.width)), limit: image.width)
        let rows = neighbours(coordinates(center.y * Double(image.height)), limit: image.height)

        var result = [SIMD3<Float>](repeating: .zero, count: size * size)
        image.pixels.withUnsafeBufferPointer { pixels in
            func pixel(_ x: Int, _ y: Int) -> SIMD3<Float> {
                let index = (y * image.width + x) * 4
                return SIMD3(Float(pixels[index]), Float(pixels[index + 1]), Float(pixels[index + 2]))
            }
            for (j, (y0, y1, fy)) in rows.enumerated() {
                for (i, (x0, x1, fx)) in columns.enumerated() {
                    let top = pixel(x0, y0) * (1 - fx) + pixel(x1, y0) * fx
                    let bottom = pixel(x0, y1) * (1 - fx) + pixel(x1, y1) * fx
                    result[j / samples * size + i / samples] += top * (1 - fy) + bottom * fy
                }
            }
        }
        let weight = 1 / Float(samples * samples * 255)
        return result.map { $0 * weight }
    }

    /// 3 × 3 mean: cuts sensor noise to a third while a needle keeps most of its contrast.
    private static func smoothed(_ source: [SIMD3<Float>]) -> [SIMD3<Float>] {
        var result = source
        for y in 1..<size - 1 {
            for x in 1..<size - 1 {
                var sum = SIMD3<Float>()
                for row in y - 1...y + 1 {
                    let index = row * size + x
                    sum += source[index - 1] + source[index] + source[index + 1]
                }
                result[y * size + x] = sum / 9
            }
        }
        return result
    }
}

