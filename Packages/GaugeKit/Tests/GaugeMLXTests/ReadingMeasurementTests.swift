import CoreGraphics
import Foundation
import GaugeCore
import GaugeFixtures
import Testing

@testable import GaugeMLX

extension VisionModelIntegrationTests {
    /// Reads the photos in the `reference` folder, if it is there, exactly as the app does.
    ///
    /// The expected values were read from the photos by eye, so the tolerance is wide.
    @Test func readsReferencePhotos() async throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../reference").standardized
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // Part of the file name, value, full scale.
        let photos: [(name: String, value: Double, range: Double)] = [
            ("10.09.29", 85, 180), ("10.10.20", 99, 120), ("10.11.08", 0, 100),
            ("10.11.15", 123.5, 300), ("12.25.20", 85.5, 100), ("12.25.49", 23.7, 80),
            ("12.26.20", 41.4, 45), ("12.26.31", 39.8, 50), ("12.26.39", 7900, 20000),
        ]
        let service = VisionModelService(modelDirectory: modelDirectory)
        let pipeline = GaugeReadingPipeline(
            reader: PrintedScaleReader(model: MLXDialReader(service: service)))
        await TextFinder.warmUp()
        await service.warmUp()
        for photo in photos {
            guard let file = files.first(where: { $0.contains(photo.name) }) else { continue }
            let image = try UprightImage.decode(Data(contentsOf: folder.appending(path: file)))
            let start = ContinuousClock.now
            let outcome = try await pipeline.read(image)
            print("PHOTO \(photo.name): \(ContinuousClock.now - start)")
            guard case .reading(let analysis) = outcome else {
                Issue.record("\(photo.name): \(outcome)")
                continue
            }
            print("PHOTO \(analysis.reading), \(analysis.confidence)")
            #expect(abs(analysis.reading.value - photo.value) < 0.03 * photo.range)
        }
        await service.unload()
    }

    /// Measures the whole reading on synthetic gauges; it does not require good numbers.
    /// Use `TEST_RUNNER_GAUGE_READING_IMAGES=development` when changing the algorithm, and
    /// `=standard` only to measure the result. A number makes 48 new images with that seed, for
    /// an unbiased check after a change. Without it nothing is measured.
    @Test func measuresReadings() async throws {
        let gauges: [GaugeParameters]
        switch ProcessInfo.processInfo.environment["GAUGE_READING_IMAGES"] {
        case "development": gauges = GaugeTestSet.make(count: 24, seed: 1)
        case "standard": gauges = GaugeTestSet.standard
        case let seed?:
            guard let seed = UInt64(seed) else { return }
            gauges = GaugeTestSet.make(count: 48, seed: seed)
        case nil: return
        }
        let service = VisionModelService(modelDirectory: modelDirectory)
        let pipeline = GaugeReadingPipeline(
            reader: PrintedScaleReader(model: MLXDialReader(service: service)))
        await TextFinder.warmUp()
        await service.warmUp()
        var (within2, within5, notRead, sureButWrong, wrongUnit) = (0, 0, 0, 0, 0)
        var times: [Duration] = []
        for (index, gauge) in gauges.enumerated() {
            let image = GaugeFixture(gauge).cgImage
            let start = ContinuousClock.now
            let outcome = try? await pipeline.read(image)
            times.append(ContinuousClock.now - start)
            guard let truth = gauge.reading, case .reading(let analysis)? = outcome else {
                notRead += 1
                print("MEASURED \(index): not read, \(times[index])")
                continue
            }
            let range = gauge.scale.maximum - gauge.scale.minimum
            let error = 100 * abs(analysis.reading.value - truth.value) / range
            if error <= 2 { within2 += 1 }
            if error <= 5 { within5 += 1 }
            if error > 5, analysis.confidence == .high { sureButWrong += 1 }
            if analysis.reading.unit != gauge.scale.unit { wrongUnit += 1 }
            print("MEASURED \(index): \(error)% off, \(analysis.confidence), \(times[index])")
        }
        times.sort()
        print("""
            MEASURED \(gauges.count) images: \(within2) within 2%, \(within5) within 5%, \
            \(notRead) not read, \(sureButWrong) wrong with high confidence, \
            \(wrongUnit) wrong units; median \(times[times.count / 2]), longest \(times.last!)
            """)
        await service.unload()
    }
}
