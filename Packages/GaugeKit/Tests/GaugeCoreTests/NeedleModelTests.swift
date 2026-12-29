import CoreGraphics
import Foundation
import GaugeFixtures
import Testing

@testable import GaugeCore

@Suite struct NeedleModelTests {
    private static let folder = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../ModelAssets/NeedleModels").standardized

    @Test func findsThePeaksOfHeatmaps() throws {
        var scalars = [Float](repeating: 0, count: 4 * 64 * 64)
        scalars[30 * 64 + 31] = 0.9
        scalars[64 * 64 + 10 * 64 + 20] = 0.6
        scalars[64 * 64 + 10 * 64 + 21] = 0.6
        let points = try #require(NeedleModel.heatmapPoints(scalars))
        #expect(points.pivot == CGPoint(x: 31, y: 30))
        #expect(abs(points.tip.x - 20.5) < 1e-6 && abs(points.tip.y - 10) < 1e-6)
        #expect(abs(points.confidence - 0.6) < 1e-6)
        #expect(NeedleModel.heatmapPoints([1, 2, 3]) == nil)
    }

    @Test func takesTheBestPoseCandidate() throws {
        var scalars = [Float](repeating: 0, count: 26 * 3)
        func set(_ row: Int, _ value: Float) { scalars[row * 3 + 1] = value }
        scalars[4 * 3] = 0.5
        for (row, value) in [4: 0.9, 5: 320, 6: 300, 7: 0.8, 8: 400, 9: 200, 10: 0.7] {
            set(row, Float(value))
        }
        let points = try #require(NeedleModel.posePoints(scalars))
        #expect(points.pivot == CGPoint(x: 320, y: 300))
        #expect(points.tip == CGPoint(x: 400, y: 200))
        #expect(abs(points.confidence - 0.7) < 1e-6)
        // The scale points' scores are 0, so they are not given.
        #expect(points.scale == nil)
        #expect(NeedleModel.posePoints([]) == nil)
    }

    /// Rows 11-25 are the scale's minimum, maximum, 25, 50 and 75%; the result is in value order.
    @Test func givesTheScalePointsLowestFirst() throws {
        var scalars = [Float](repeating: 0, count: 26)
        scalars[4] = 0.9
        for point in 2..<7 {
            scalars[5 + 3 * point] = Float(100 * point)
            scalars[6 + 3 * point] = Float(point)
            scalars[7 + 3 * point] = 0.9
        }
        let scale = try #require(NeedleModel.posePoints(scalars)?.scale)
        #expect(scale.map(\.x) == [200, 400, 500, 600, 300])

        scalars[7 + 3 * 5] = 0.2
        #expect(NeedleModel.posePoints(scalars)?.scale == nil)
    }

    /// Needs the files made by `scripts/convert_needle_models.sh`.
    @Test(
        .enabled(if: FileManager.default.fileExists(atPath: folder.path)),
        arguments: [
            (NeedleModel.Kind.gaugelens, "GaugelensPoints"), (NeedleModel.Kind.pose, "GaugePose"),
        ])
    func findsTheNeedleOfASyntheticGauge(kind: NeedleModel.Kind, name: String) async throws {
        let gauge = GaugeParameters()
        let image = GaugeFixture(gauge).cgImage
        let model = NeedleModel(
            kind, modelURL: Self.folder.appending(path: "\(name).mlmodelc"))
        try await model.prepare()
        let reader = PrintedScaleReader(withoutModel: model)
        let bounds = try #require(try await reader.readDial(in: image).bounds)
        let needle = try #require(
            try await model.findNeedle(
                in: image,
                center: NormalizedPoint(
                    x: (bounds.minX + bounds.maxX) / 2, y: (bounds.minY + bounds.maxY) / 2),
                radius: (bounds.maxX - bounds.minX) / 2))
        let difference = abs(needle.angle - (try #require(gauge.needleAngle)))
        #expect(min(difference, 360 - difference) < 5, "\(needle)")
        await model.unload()
    }
}
