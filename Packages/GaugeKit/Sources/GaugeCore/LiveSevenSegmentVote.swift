import Foundation

extension SevenSegmentReading {
    /// The live vote of one frame: the MAIN line's text (the tallest digits) and that line's
    /// confidence. Other lines (clock, unit, small secondary numbers) do not vote. No line, or
    /// an empty main line, is a frame without a value.
    public var liveResult: LiveFrameResult {
        guard let mainLineIndex, lines.indices.contains(mainLineIndex) else { return .nothing }
        let line = lines[mainLineIndex]
        let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .nothing : .sevenSegment(text: text, confidence: line.confidence)
    }
}
