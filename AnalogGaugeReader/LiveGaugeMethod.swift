import CoreGraphics
import Foundation
import GaugeCore

/// The gauge methods offered for live reading: only the Core ML ones. The language-model
/// methods take seconds per frame, so they are not offered.
enum LiveGaugeMethod: String, CaseIterable, Identifiable {
    case gaugelens, mv2npp, crossCheck

    var id: String { rawValue }

    var name: String {
        switch self {
        case .gaugelens: "gaugelens"
        case .mv2npp: "mv2npp-gauge-pose"
        case .crossCheck: "gaugelens + mv2npp 互相檢查"
        }
    }

    /// Parameter counts are the weight constants in each compiled model's `model.mil`, counted
    /// with `scripts/count_model_params.py` (BatchNorm already folded into the convolutions).
    static let gaugelensLine = "gaugelens（ResNet-18 熱圖）— 約 15.4 M 參數"
    static let mv2nppLine = "mv2npp-gauge-pose（YOLO11s-pose）— 約 9.7 M 參數"
    static let visionLine = "Apple Vision 文字辨識（讀刻度數字）— 參數未公開"

    /// The 「參與辨識的模型」 lines.
    var models: [String] {
        switch self {
        case .gaugelens: [Self.gaugelensLine, Self.visionLine]
        case .mv2npp: [Self.mv2nppLine, Self.visionLine]
        case .crossCheck: [Self.gaugelensLine, Self.mv2nppLine, Self.visionLine]
        }
    }

    /// Gauge photos the simulator sends instead of camera frames.
    static let testImages = ["gauge-01.jpg", "gauge-02.jpg"]

    /// Nothing is loaded until the first frame is read.
    func recognizer() -> LiveRecognizer {
        let title = "即時辨識：\(name)"
        switch self {
        case .gaugelens, .mv2npp:
            let method = (self == .gaugelens ? ReadingMethod.gaugelens : .mv2npp).make()
            return LiveRecognizer(
                title: title, models: models, testImages: Self.testImages,
                read: { image in LiveGaugeVote.result(try await method.read(image)) },
                release: { Task { await method.release() } })
        case .crossCheck:
            let first = ReadingMethod.gaugelens.make()
            let second = ReadingMethod.mv2npp.make()
            return LiveRecognizer(
                title: title, models: models, testImages: Self.testImages,
                read: { image in
                    // A method that fails counts as one without a value; the other still votes.
                    let a = (try? await first.read(image)) ?? .unclearAnswer("")
                    let b = (try? await second.read(image)) ?? .unclearAnswer("")
                    return LiveGaugeVote.crossChecked(a, b)
                },
                release: {
                    Task {
                        await first.release()
                        await second.release()
                    }
                })
        }
    }
}

/// One opened live screen; keeps its recognizer so the same models are released on closing.
struct LiveSession: Identifiable, Hashable {
    let id = UUID()
    let recognizer: LiveRecognizer

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
