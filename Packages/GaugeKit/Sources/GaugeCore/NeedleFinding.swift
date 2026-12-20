import CoreGraphics

/// Finds the needle of a dial whose position is known at least roughly.
public protocol NeedleFinding: Sendable {
    /// Does the slow work that is needed only once, such as loading a model. Optional.
    func prepare() async throws

    /// - Parameters:
    ///   - image: Must already be upright.
    ///   - center: Dial centre.
    ///   - radius: Dial radius as a fraction of the image width, as in `GaugeCalibration`.
    /// - Returns: `nil` when nothing looks like a needle.
    func findNeedle(
        in image: CGImage, center: NormalizedPoint, radius: Double
    ) async throws -> NeedleDetection?
}

extension NeedleFinding {
    public func prepare() async throws {}
}

extension NeedleDetector: NeedleFinding {
    public func findNeedle(
        in image: CGImage, center: NormalizedPoint, radius: Double
    ) async throws -> NeedleDetection? {
        guard let pixels = GaugeImage(image) else { throw GaugeReadingError.unreadableImage }
        return detect(in: pixels, center: center, radius: radius)
    }
}
