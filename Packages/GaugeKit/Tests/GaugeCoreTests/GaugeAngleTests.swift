import Testing
import GaugeCore

@Suite struct GaugeAngleTests {
    @Test(arguments: [
        (0.0, 0.0),
        (359.5, 359.5),
        (360.0, 0.0),
        (765.0, 45.0),
        (-90.0, 270.0),
        (-360.0, 0.0),
        (-1e-20, 0.0),
    ])
    func normalizesIntoASingleTurn(input: Double, expected: Double) {
        #expect(GaugeAngle.normalized(input) == expected)
    }
}
