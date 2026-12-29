import CoreGraphics
import CoreML
import Foundation
import Testing

@testable import GaugeCore

/// Accuracy and speed of `SevenSegmentReader` with the real model. Opt-in, because it takes
/// minutes: `TEST_RUNNER_SEVENSEG_MEASURE=1` (add `TEST_RUNNER_SEVENSEG_REPORT=/tmp/x.txt` to save
/// the report, `TEST_RUNNER_SEVENSEG_SYNTHETIC_COUNT=n` for fewer synthetic images,
/// `TEST_RUNNER_SEVENSEG_MODEL=/path/X.mlpackage` to measure another model than the committed one,
/// e.g. a fine-tuned candidate before it replaces it). Measure speed only in Release.
@Suite(.serialized) struct SevenSegmentMeasurementTests {
    private static let environment = ProcessInfo.processInfo.environment
    private static let isEnabled = environment["SEVENSEG_MEASURE"] != nil
    private static let root = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../..").standardized

    private static func makeReader() async throws -> (SevenSegmentReader, SevenSegmentDetector) {
        let package = environment["SEVENSEG_MODEL"].map { URL(filePath: $0) }
            ?? root.appending(path: "ModelAssets/SevenSegment/SevenSegmentDetector.mlpackage")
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

    /// The user's Mitutoyo photos in the git-ignored `reference/digital_seven_segment/` (validation
    /// only, never training data), if present: every photo shows `-0.02365`. Reports the whole
    /// reading (all lines) and the main line; asserts nothing, because the photos are optional.
    @Test(.enabled(if: isEnabled)) func measuresReferencePhotos() async throws {
        let folder = Self.root.appending(path: "reference/digital_seven_segment")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted()
        guard !files.isEmpty else {
            Self.report(["no reference photos at \(folder.path)"], name: "reference")
            return
        }
        let (reader, detector) = try await Self.makeReader()
        var lines: [String] = []
        var exact = 0
        for file in files {
            let reading = try await reader.read(photo: try Data(contentsOf: folder.appending(path: file)))
            let main = reading.mainLineIndex.map { reading.lines[$0].text } ?? ""
            if reading.text == "-0.02365" { exact += 1 }
            lines.append(String(
                format: "%@  read %@  main line %@  confidence %.2f  %@", file,
                reading.text.isEmpty ? "(nothing)" : reading.text.replacingOccurrences(of: "\n", with: " / "),
                main.isEmpty ? "(nothing)" : main, reading.confidence, reading.text == "-0.02365" ? "OK" : "WRONG"))
        }
        await detector.unload()
        lines.append("exactly -0.02365: \(exact) / \(files.count)")
        Self.report(lines, name: "reference")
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

    /// The process's physical footprint now and its peak so far, in bytes.
    private static func footprint() -> (current: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (info.phys_footprint, UInt64(max(0, info.ledger_phys_footprint_peak)))
    }

    /// Peak memory for the model information in the app: load the model and read a photo
    /// enlarged to 3072 px (the largest `UprightImage` gives), as the other methods were measured.
    /// Run it alone (`-only-testing:`), so that the process's peak is not from another test.
    @Test(.enabled(if: isEnabled)) func measuresMemory() async throws {
        let folder = Self.root.appending(path: "AnalogGaugeReader/SimulationImages")
        let catalog = try SimulationCatalog.load(from: folder)
        let photo = try #require(catalog.images.first { $0.kind == .sevenSegment })
        let source = try UprightImage.decode(try Data(contentsOf: folder.appending(path: photo.file)))
        let scale = 3072 / Double(max(source.width, source.height))
        let width = Int(Double(source.width) * scale), height = Int(Double(source.height) * scale)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let before = Self.footprint()
        let (reader, detector) = try await Self.makeReader()
        var reading = SevenSegmentReading.empty
        for _ in 0..<3 { reading = try await reader.read(image) }
        let after = Self.footprint()
        await detector.unload()
        let megabyte = 1024.0 * 1024.0
        Self.report([String(
            format: "memory: before %.0f MB (peak %.0f MB), after reading %dx%d %.0f MB, peak %.0f MB, peak increase %.0f MB; read %@",
            Double(before.current) / megabyte, Double(before.peak) / megabyte, width, height,
            Double(after.current) / megabyte, Double(after.peak) / megabyte,
            Double(after.peak - before.current) / megabyte, reading.text)], name: "memory")
    }
}
