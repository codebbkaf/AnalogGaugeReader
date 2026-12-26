import CoreGraphics
import Foundation

/// Reads the number on a seven-segment display in a whole photo.
///
/// The detector was trained on 320×320 images of displays, so a small display in a large photo
/// has to be looked at more closely. The steps:
/// 1. Search: the whole photo and overlapping tiles (`tileSide(forLongerSide:)`, half a tile
///    apart). Characters cut by a tile edge, and digits smaller than `minimumDigitHeight` in the
///    detector's input, are ignored. Duplicates from different tiles are merged; the class with
///    the highest summed confidence wins.
/// 2. Group digits that sit next to each other at the same height and size into clusters; `.` and
///    `-` join the cluster around them. Each cluster is scored (see `score(_:)`).
/// 3. Look closely: for the `candidateCount` best clusters, run the detector again on a square
///    around the cluster, sized so that the digits are about `closeUpDigitHeight` input pixels
///    high. Dark displays with coloured light (LEDs) are looked at with
///    `SevenSegmentInputFilter.dimUnsaturated` first, so that unlit grey segments do not turn
///    every digit into an 8.
/// 4. The best close-up cluster, without a trailing unit symbol (`withoutUnitSymbol(_:)`), is
///    decoded by `SevenSegmentDecoder`. Boxes are in pixels of the given image.
public struct SevenSegmentReader: Sendable {
    /// Digits smaller than this many input pixels are ignored in the search (they are smaller
    /// than nearly all training digits and mostly wrong).
    static let minimumDigitHeight = 12.0
    /// The close-up makes digits about this many input pixels high (training digits: median 33,
    /// 95% under 69).
    static let closeUpDigitHeight = 65.0
    /// The close-up square is at least this many times as wide as the cluster.
    static let closeUpWidthFactor = 1.5
    /// The close-up enlarges the image at most this much.
    static let maximumCloseUpEnlargement = 1.0
    /// Neighbouring digits in a cluster are at most this many digit heights apart (right edge to
    /// right edge).
    static let maximumPitch = 1.4
    /// Clusters looked at closely.
    static let candidateCount = 3

    private let detector: any SevenSegmentDetecting
    public var decoder: SevenSegmentDecoder

    public init(detector: any SevenSegmentDetecting, decoder: SevenSegmentDecoder = SevenSegmentDecoder()) {
        self.detector = detector
        self.decoder = decoder
    }

    /// Decodes a photo file with `UprightImage` (EXIF orientation applied) and reads it.
    public func read(photo data: Data) async throws -> SevenSegmentReading {
        try await read(UprightImage.decode(data))
    }

    /// - Parameter image: Upright pixels, for example from `UprightImage.decode(_:)`.
    /// - Returns: `SevenSegmentReading.empty` when no display was found.
    public func read(_ image: CGImage) async throws -> SevenSegmentReading {
        let size = CGSize(width: image.width, height: image.height)
        guard size.width >= 1, size.height >= 1 else { return .empty }

        var found: [SevenSegmentCharacter] = []
        for area in Self.searchAreas(width: size.width, height: size.height) {
            try Task.checkCancellation()
            let characters = try await detector.characters(in: image, area: area, filter: .none) ?? []
            found += characters.filter {
                Self.isUsable($0, area: area, imageSize: size, inputSide: detector.inputSide)
            }
        }
        let candidates = Self.clusters(Self.merge(found))
            .map { ($0, score($0)) }
            .sorted { $0.1 > $1.1 }
            .prefix(Self.candidateCount)

        var best: (characters: [SevenSegmentCharacter], score: Double)?
        for (cluster, _) in candidates {
            try Task.checkCancellation()
            guard let closeUp = try await lookClosely(at: cluster, in: image) else { continue }
            let value = score(closeUp)
            if value > best?.score ?? -1 { best = (closeUp, value) }
        }
        guard let best else { return .empty }
        return decoder.decode(Self.withoutUnitSymbol(best.characters))
    }

    // MARK: - Search

    /// The tile side in image pixels for a photo whose longer side is `longerSide`.
    static func tileSide(forLongerSide longerSide: Double) -> Double {
        max(640, 0.4 * longerSide)
    }

    /// The whole image as a centred square, then overlapping square tiles half a tile apart.
    static func searchAreas(width: Double, height: Double) -> [CGRect] {
        let longer = max(width, height)
        var areas = [CGRect(x: (width - longer) / 2, y: (height - longer) / 2, width: longer, height: longer)]
        let tile = tileSide(forLongerSide: longer)
        guard tile < longer else { return areas }
        let step = tile / 2
        func starts(_ length: Double) -> [Double] {
            guard length > tile else { return [(length - tile) / 2] }
            let count = Int(((length - tile) / step).rounded(.up)) + 1
            return (0..<count).map { min(Double($0) * step, length - tile) }
        }
        for y in starts(height) {
            for x in starts(width) {
                areas.append(CGRect(x: x, y: y, width: tile, height: tile))
            }
        }
        return areas
    }

    /// `false` for tiny digits and for characters cut by an edge of `area` that lies inside the
    /// image.
    static func isUsable(
        _ character: SevenSegmentCharacter, area: CGRect, imageSize: CGSize, inputSide: Int
    ) -> Bool {
        let box = character.box
        if character.symbol.isDigit,
           Double(box.height) * Double(inputSide) / Double(area.width) < minimumDigitHeight {
            return false
        }
        let cutLeft = area.minX > 0 && box.minX < area.minX - 1
        let cutRight = area.maxX < imageSize.width && box.maxX > area.maxX + 1
        let cutTop = area.minY > 0 && box.minY < area.minY - 1
        let cutBottom = area.maxY < imageSize.height && box.maxY > area.maxY + 1
        return !(cutLeft || cutRight || cutTop || cutBottom)
    }

    private enum Kind: Hashable {
        case digit, dot, minus
        init(_ symbol: SevenSegmentCharacter.Symbol) {
            switch symbol {
            case .digit: self = .digit
            case .dot: self = .dot
            case .minus: self = .minus
            }
        }
    }

    /// One character per place: going from the most confident, a character joins the group of a
    /// character of the same kind (digit, `.`, `-`) when the centre of one lies inside the other.
    /// Each group keeps the class with the highest summed confidence, with the box and confidence
    /// of its most confident member.
    static func merge(_ characters: [SevenSegmentCharacter]) -> [SevenSegmentCharacter] {
        var groups: [[SevenSegmentCharacter]] = []
        for character in characters.sorted(by: { $0.confidence > $1.confidence }) {
            let index = groups.firstIndex { group in
                let first = group[0]
                return Kind(first.symbol) == Kind(character.symbol)
                    && (first.box.contains(center(character.box)) || character.box.contains(center(first.box)))
            }
            if let index { groups[index].append(character) } else { groups.append([character]) }
        }
        return groups.compactMap { group in
            var votes: [SevenSegmentCharacter.Symbol: Double] = [:]
            for member in group { votes[member.symbol, default: 0] += member.confidence }
            // Ties go to the symbol of the most confident member.
            let winner = group.map(\.symbol).max { votes[$0]! < votes[$1]! }
            return group.first { $0.symbol == winner }
        }
    }

    /// Digits that sit next to each other at the same height and size, each with the `.` and `-`
    /// around them. A `.` or `-` with no digit near it is in no cluster.
    static func clusters(_ characters: [SevenSegmentCharacter]) -> [[SevenSegmentCharacter]] {
        let digits = characters.filter(\.symbol.isDigit)
        var parent = Array(digits.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { i = parent[i] }
            return i
        }
        for i in digits.indices {
            for j in digits.indices where j > i {
                let (a, b) = (digits[i].box, digits[j].box)
                let (low, high) = (min(a.height, b.height), max(a.height, b.height))
                guard high / low <= 1.4 else { continue }
                guard min(a.maxY, b.maxY) - max(a.minY, b.minY) >= 0.6 * low else { continue }
                // Right edges, because a 1 lights only the right segments of its cell.
                guard abs(a.maxX - b.maxX) <= Self.maximumPitch * high else { continue }
                parent[root(i)] = root(j)
            }
        }
        var groups: [Int: [SevenSegmentCharacter]] = [:]
        var order: [Int] = []
        for i in digits.indices {
            let key = root(i)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(digits[i])
        }
        return order.map { key in
            let group = groups[key]!
            let bounds = group.map(\.box).reduce(CGRect.null) { $0.union($1) }
            let h = median(group.map { Double($0.box.height) })
            let marks = characters.filter { mark in
                guard !mark.symbol.isDigit else { return false }
                let c = center(mark.box)
                // A 1 lights only the right of its cell, so allow room for a `-` before it.
                return Double(c.x) >= Double(bounds.minX) - 1.6 * h && Double(c.x) <= Double(bounds.maxX) + 0.3 * h
                    && Double(c.y) >= Double(bounds.minY) - 0.1 * h && Double(c.y) <= Double(bounds.maxY) + 0.3 * h
            }
            return group + marks
        }
    }

    /// Digits that light both the top and the bottom segment, so their box is as high as the row.
    /// (Boxes enclose the lit segments: a 1, 4 or 7 is legitimately shorter.)
    static let fullHeightDigits: Set<Int> = [0, 2, 3, 5, 6, 8, 9]

    /// Drops the last digit when it looks like a unit symbol shown in segments (`°` read as 9,
    /// `c` read as 6): with at least three digits, it is a full-height digit, yet shorter than
    /// the others, and its top or bottom is clearly off theirs.
    static func withoutUnitSymbol(_ characters: [SevenSegmentCharacter]) -> [SevenSegmentCharacter] {
        let digits = characters.filter(\.symbol.isDigit).sorted { $0.box.midX < $1.box.midX }
        guard digits.count >= 3, let last = digits.last,
              case .digit(let value) = last.symbol, fullHeightDigits.contains(value)
        else { return characters }
        // The row's top and bottom where the last digit is, from the other full-height digits (a
        // straight line through them, because rows are often tilted or in perspective).
        let reference = digits.dropLast().filter {
            if case .digit(let v) = $0.symbol { fullHeightDigits.contains(v) } else { false }
        }
        guard !reference.isEmpty else { return characters }
        let x = Double(last.box.midX)
        let top = fitted(reference.map { (Double($0.box.midX), Double($0.box.minY)) }, at: x)
        let bottom = fitted(reference.map { (Double($0.box.midX), Double($0.box.maxY)) }, at: x)
        let height = bottom - top
        guard height > 0 else { return characters }
        let isShort = Double(last.box.height) < 0.92 * height
        let isOff = Double(last.box.minY) - top > 0.12 * height || bottom - Double(last.box.maxY) > 0.12 * height
        guard isShort && isOff else { return characters }
        return characters.filter { $0 != last }
    }

    /// The least-squares line through `points` evaluated at `x`; the mean y for a single point
    /// or points with one x.
    static func fitted(_ points: [(x: Double, y: Double)], at x: Double) -> Double {
        let n = Double(points.count)
        let meanX = points.map(\.x).reduce(0, +) / n
        let meanY = points.map(\.y).reduce(0, +) / n
        let sxx = points.reduce(0) { $0 + ($1.x - meanX) * ($1.x - meanX) }
        guard sxx > 1e-9 else { return meanY }
        let sxy = points.reduce(0) { $0 + ($1.x - meanX) * ($1.y - meanY) }
        return meanY + sxy / sxx * (x - meanX)
    }

    // MARK: - Scoring

    /// The decoded main line's confidence sum (digits count fully, `.` and `-` half), times how
    /// evenly its digits are spaced (0.3...1).
    func score(_ cluster: [SevenSegmentCharacter]) -> Double {
        let reading = decoder.decode(Self.withoutUnitSymbol(cluster))
        guard let index = reading.mainLineIndex else { return 0 }
        let line = reading.lines[index]
        let sum = line.characters.reduce(0) { $0 + $1.confidence * ($1.symbol.isDigit ? 1 : 0.5) }
        return sum * Self.regularity(line.characters.filter(\.symbol.isDigit))
    }

    /// 1 for evenly spaced digit centres, down to 0.3 for very uneven ones.
    static func regularity(_ digits: [SevenSegmentCharacter]) -> Double {
        guard digits.count >= 3 else { return 1 }
        let xs = digits.map { Double($0.box.midX) }.sorted()
        let gaps = zip(xs.dropFirst(), xs).map { $0 - $1 }
        let mean = gaps.reduce(0, +) / Double(gaps.count)
        let spread = gaps.max()! - gaps.min()!
        return min(1, max(0.3, 1 - spread / max(mean, 1) * 0.5))
    }

    // MARK: - Close-up

    /// The best cluster in a close-up of `cluster` that overlaps it; `nil` when there is none.
    private func lookClosely(
        at cluster: [SevenSegmentCharacter], in image: CGImage
    ) async throws -> [SevenSegmentCharacter]? {
        let digits = cluster.filter(\.symbol.isDigit)
        guard !digits.isEmpty else { return nil }
        let bounds = cluster.map(\.box).reduce(CGRect.null) { $0.union($1) }
        let height = Self.median(digits.map { Double($0.box.height) })
        let side = max(
            height * Double(detector.inputSide) / Self.closeUpDigitHeight,
            Double(bounds.width) * Self.closeUpWidthFactor,
            Double(detector.inputSide) / Self.maximumCloseUpEnlargement)
        let (width, length) = (Double(image.width), Double(image.height))
        let longer = max(width, length)
        // A close-up that would show the whole image anyway is the search's whole-image area, so
        // that it sees exactly the same input.
        let area = side >= longer
            ? CGRect(x: (width - longer) / 2, y: (length - longer) / 2, width: longer, height: longer)
            : CGRect(x: Double(bounds.midX) - side / 2, y: Double(bounds.midY) - side / 2, width: side, height: side)
        var results: [[SevenSegmentCharacter]?] = []
        for filter in [SevenSegmentInputFilter.dimUnsaturated(display: bounds), .none] {
            guard let characters = try await detector.characters(in: image, area: area, filter: filter) else {
                results.append(nil)
                continue
            }
            let overlapping = Self.clusters(Self.merge(characters)).filter { candidate in
                let box = candidate.map(\.box).reduce(CGRect.null) { $0.union($1) }
                let common = box.intersection(bounds)
                return !common.isNull && common.width > 0 && common.height > 0
            }
            results.append(overlapping.max { score($0) < score($1) })
        }
        let (filtered, unfiltered) = (results[0], results[1])
        guard let filtered else { return unfiltered }
        guard let unfiltered else { return filtered }
        return Self.lostOnlyUnlitSegments(filtered, comparedWith: unfiltered) ? filtered : unfiltered
    }

    /// `true` when every character of `unfiltered` that `filtered` lacks could be unlit segments
    /// shown in grey: an 8 (all segments) or a `-`. Any other lost character means the filter
    /// darkened lit segments too.
    static func lostOnlyUnlitSegments(
        _ filtered: [SevenSegmentCharacter], comparedWith unfiltered: [SevenSegmentCharacter]
    ) -> Bool {
        unfiltered.allSatisfy { character in
            if character.symbol == .digit(8) || character.symbol == .minus { return true }
            return filtered.contains { other in
                Kind(other.symbol) == Kind(character.symbol)
                    && (other.box.contains(center(character.box)) || character.box.contains(center(other.box)))
            }
        }
    }

    // MARK: - Helpers

    private static func center(_ box: CGRect) -> CGPoint {
        CGPoint(x: box.midX, y: box.midY)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
