import CoreGraphics
import Foundation
import Vision

/// Reads the numbers of Excel-style charts and tables with Apple's Vision framework, on the
/// device: tables with `RecognizeDocumentsRequest`, chart data labels with text recognition
/// and `ChartLayout`'s alignment rules.
@available(iOS 26.0, macOS 26.0, *)
public struct ChartTableReader: Sendable {
    public static let languages = [
        Locale.Language(identifier: "zh-Hant"), Locale.Language(identifier: "en-US"),
    ]

    public init() {}

    /// Reads a photo or image file (EXIF orientation applied).
    public func read(photo data: Data) async throws -> ChartTableReading {
        try await read(UprightImage.decode(data))
    }

    /// Reads an upright image.
    public func read(_ image: CGImage) async throws -> ChartTableReading {
        let size = CGSize(width: image.width, height: image.height)

        var documents = RecognizeDocumentsRequest()
        documents.textRecognitionOptions.useLanguageCorrection = false
        documents.textRecognitionOptions.recognitionLanguages = Self.languages
        let observations = try await documents.perform(on: image)
        try Task.checkCancellation()
        let table = observations.flatMap(\.document.tables).max { $0.rows.count < $1.rows.count }
            .map { table in
                ChartLayout.Table(
                    cells: table.rows.map { row in
                        row.map { $0.content.text.transcript.trimmingCharacters(in: .whitespacesAndNewlines) }
                    },
                    box: table.boundingRegion.boundingBox.toImageCoordinates(size, origin: .upperLeft))
            }

        var text = RecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = false
        text.recognitionLanguages = Self.languages
        let lines = try await text.perform(on: image)
        try Task.checkCancellation()

        var texts: [ChartText] = []
        var words: [ChartText] = []
        for line in lines {
            guard let candidate = line.topCandidates(1).first else { continue }
            let lineBox = line.boundingBox.toImageCoordinates(size, origin: .upperLeft)
            texts.append(ChartText(text: candidate.string, box: lineBox))
            // Vision joins neighbouring labels into one line, so every word gets its own box.
            let string = candidate.string
            var start = string.startIndex
            while start < string.endIndex {
                guard !string[start].isWhitespace else {
                    start = string.index(after: start)
                    continue
                }
                let end = string[start...].firstIndex(where: \.isWhitespace) ?? string.endIndex
                let range = start..<end
                let box = candidate.boundingBox(for: range)?.boundingBox
                    .toImageCoordinates(size, origin: .upperLeft) ?? lineBox
                words.append(ChartText(text: String(string[range]), box: box))
                start = end
            }
        }

        let result = ChartLayout.analyse(words: words, table: table)
        return ChartTableReading(table: result.table, pairs: result.pairs, texts: texts)
    }
}
