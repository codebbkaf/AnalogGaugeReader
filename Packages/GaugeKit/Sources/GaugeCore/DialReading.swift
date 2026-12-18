import CoreGraphics

/// Reads the printed parts of a dial: where it is, its numbers, unit and range.
///
/// It never reads the needle; `NeedleDetector` does that.
public protocol DialReading: Sendable {
    /// Does the slow work that is needed only once, such as loading a model. Optional:
    /// `readDial(in:)` also works without it.
    func prepare() async throws

    /// `image` must already be upright. The result may be partial: what could not be read is
    /// `nil` or left out. Throws `CancellationError` when cancelled.
    func readDial(in image: CGImage) async throws -> DialObservation
}

extension DialReading {
    public func prepare() async throws {}
}
