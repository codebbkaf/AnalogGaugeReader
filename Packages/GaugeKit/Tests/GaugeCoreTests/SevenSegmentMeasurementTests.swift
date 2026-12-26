import CoreGraphics
import CoreML
import Foundation
import Testing

@testable import GaugeCore

/// Accuracy and speed of `SevenSegmentReader` with the real model. Opt-in, because it takes
/// minutes: `TEST_RUNNER_SEVENSEG_MEASURE=1` (add `TEST_RUNNER_SEVENSEG_REPORT=/tmp/x.txt` to save
/// the report, `TEST_RUNNER_SEVENSEG_SYNTHETIC_COUNT=n` for fewer synthetic images). Measure
/// speed only in Release.
@Suite(.serialized) struct SevenSegmentMeasurementTests {
    private static let environment = ProcessInfo.processInfo.environment
    private static let isEnabled = environment["SEVENSEG_MEASURE"] != nil
    private static let root = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../..").standardized

    private static func makeReader() async throws -> (SevenSegmentReader, SevenSegmentDetector) {
        let package = root.appending(path: "ModelAssets/SevenSegment/SevenSegmentDetector.mlpackage")
        let detector = SevenSegmentDetector(modelURL: try await MLModel.compileModel(at: package))
        try await detector.prepare()
        return (SevenSegmentReader(detector: detector), detector)
    }

    private static func report(_ lines: [String], name: String) {
        let text = lines.joined(separator: "\n")
        print(text)
        if let path = environment["SEVENSEG_REPORT"] {
            let url = URL(filePath: path)
            let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            try? (previous + "== \(name)\n" + text + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// The seven-segment photos of `SimulationImages`: the main line must equal the answer's
    /// `text` exactly.
    @Test(.enabled(if: isEnabled)) func measuresTaskPhotos() async throws {
        let folder = Self.root.appending(path: "AnalogGaugeReader/SimulationImages")
        let catalog = try SimulationCatalog.load(from: folder)
        let (reader, detector) = try await Self.makeReader()
        var lines: [String] = []
        var correct = 0
        var times: [Double] = []
        let photos = catalog.images.filter { $0.kind == .sevenSegment }
        for photo in photos {
            let data = try Data(contentsOf: folder.appending(path: photo.file))
            let clock = ContinuousClock()
            var reading = SevenSegmentReading.empty
            let duration = try await clock.measure { reading = try await reader.read(photo: data) }
            let seconds = Double(duration.components.attoseconds) / 1e18 + Double(duration.components.seconds)
            times.append(seconds)
            let main = reading.mainLineIndex.map { reading.lines[$0].text } ?? ""
            let isCorrect = main == photo.answers.text
            if isCorrect { correct += 1 }
            lines.append(String(
                format: "%@  expected %@  read %@  %@  confidence %.2f  %.3f s",
                photo.id, photo.answers.text ?? "?", main.isEmpty ? "(nothing)" : main,
                isCorrect ? "OK" : "WRONG", reading.confidence, seconds))
        }
        await detector.unload()
        let share = Double(correct) / Double(photos.count)
        lines.append(String(
            format: "fully correct %d / %d = %.1f%%  time mean %.3f s, max %.3f s",
            correct, photos.count, 100 * share, times.reduce(0, +) / Double(times.count), times.max() ?? 0))
        Self.report(lines, name: "task photos")
        #expect(share >= 0.7)
        #if !DEBUG
        #expect(times.reduce(0, +) / Double(times.count) <= 0.2)
        #endif
    }

    /// The synthetic validation set (`TrainingData/sevenseg/val`, made by `generate.py`), if present.
    /// An image is right when the reading's text equals the decoded true characters; two-line
    /// displays are counted apart, because the reader returns one display row cluster.
    @Test(.enabled(if: isEnabled)) func measuresSyntheticValidationSet() async throws {
        let folder = Self.root.appending(path: "TrainingData/sevenseg/val")
        guard FileManager.default.fileExists(atPath: folder.appending(path: "labels").path) else {
            Self.report(["no synthetic validation set at \(folder.path)"], name: "synthetic")
            return
        }
        let limit = Self.environment["SEVENSEG_SYNTHETIC_COUNT"].flatMap(Int.init) ?? 2000
        let (reader, detector) = try await Self.makeReader()
        let decoder = SevenSegmentDecoder()
        var single = (count: 0, correct: 0)
        var double = (count: 0, oneLine: 0)
        var wholeImageCorrect = 0
        var total = 0
        var failures: [String] = []
        for index in 0..<limit {
            let name = String(format: "%06d", index)
            guard let labels = try? String(
                contentsOf: folder.appending(path: "labels/\(name).txt"), encoding: .utf8),
                let data = try? Data(contentsOf: folder.appending(path: "images/\(name).jpg"))
            else { continue }
            let truth = labels.split(separator: "\n").compactMap { line -> SevenSegmentCharacter? in
                let v = line.split(separator: " ").compactMap { Double($0) }
                guard v.count == 5 else { return nil }
                return SevenSegmentCharacter(
                    classIndex: Int(v[0]),
                    box: CGRect(x: (v[1] - v[3] / 2) * 320, y: (v[2] - v[4] / 2) * 320, width: v[3] * 320, height: v[4] * 320),
                    confidence: 1)
            }
            let expected = decoder.decode(truth)
            let image = try UprightImage.decode(data)
            let reading = try await reader.read(image)
            // The model and decoder alone on the whole image, as measured in US-003.
            let whole = decoder.decode(
                try await detector.characters(in: image, area: CGRect(x: 0, y: 0, width: 320, height: 320), filter: .none) ?? [])
            total += 1
            if whole.text == expected.text { wholeImageCorrect += 1 }
            if expected.lines.count <= 1 {
                single.count += 1
                if reading.text == expected.text { single.correct += 1 } else if failures.count < 40 {
                    failures.append("\(name): expected \(expected.text) read \(reading.text)")
                }
            } else {
                double.count += 1
                if expected.lines.map(\.text).contains(reading.text) { double.oneLine += 1 }
            }
        }
        await detector.unload()
        let lines = [
            "images \(total)",
            String(format: "one-line displays: %d / %d exactly right (%.2f%%)", single.correct, single.count,
                   100 * Double(single.correct) / Double(max(1, single.count))),
            String(format: "two-line displays: one of the lines exactly right in %d / %d (%.2f%%)", double.oneLine,
                   double.count, 100 * Double(double.oneLine) / Double(max(1, double.count))),
            String(format: "model + decoder on the whole image (no reader steps): %d / %d all lines right (%.2f%%)",
                   wholeImageCorrect, total, 100 * Double(wholeImageCorrect) / Double(max(1, total))),
            "first failures:",
        ] + failures
        Self.report(lines, name: "synthetic")
    }
}
