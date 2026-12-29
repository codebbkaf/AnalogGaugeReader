import GaugeCore
import GaugeMLX
import SwiftUI

/// Reads one photo with each method in turn and shows all results.
struct ComparisonView: View {
    let photo: GaugePhoto
    let methods: [ReadingMethod]
    let model: MethodComparisonModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var wasInterrupted = false

    var body: some View {
        // Side by side on a phone in landscape, to leave room for the results.
        let isCompact = verticalSizeClass == .compact
        let layout = isCompact
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
            : AnyLayout(VStackLayout(spacing: 16))
        ScrollView {
            layout {
                Image(photo.image, scale: 1, label: Text("所選的儀表照片"))
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 240)
                VStack(spacing: 12) {
                    if wasInterrupted { InterruptedNote() }
                    ForEach(methods) { method in
                        MethodResultView(method: method, state: model.states[method.id] ?? .waiting)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: isCompact ? 800 : 480)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Group {
                if model.isRunning {
                    Button(role: .cancel) {
                        model.cancel()
                        dismiss()
                    } label: {
                        Text("取消").frame(maxWidth: .infinity)
                    }
                } else {
                    Button(action: start) { Text("重新辨識").frame(maxWidth: .infinity) }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .frame(maxWidth: 480)
            .padding()
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .navigationTitle(model.isRunning ? "辨識中" : "辨識結果")
        .navigationBarTitleDisplayMode(.inline)
        // While it runs, 取消 is the way back.
        .navigationBarBackButtonHidden(model.isRunning)
        .onAppear(perform: start)
        .onDisappear { model.cancel() }
        .runsModelsInForegroundOnly(isRunning: model.isRunning, wasInterrupted: $wasInterrupted) {
            model.cancel()
        }
    }

    private func start() {
        model.start(photo.image, methods.map { ($0.id, $0.make()) })
    }
}

private struct MethodResultView: View {
    let method: ReadingMethod
    let state: MethodComparisonModel.State

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(method.name).font(.headline)
                if method.isDemo {
                    Text("模擬器示範資料")
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.yellow.opacity(0.3), in: .capsule)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .waiting:
            note("等待中")
        case .preparing:
            progress("載入模型…")
        case .reading:
            progress("辨識中…")
        case .finished(let outcome, let loading, let reading):
            result(outcome)
            note("辨識 \(Self.seconds(reading)) · 載入 \(Self.seconds(loading))")
        case .failed(let error):
            failure("無法執行")
            note(Self.explanation(of: error))
        }
    }

    @ViewBuilder private func result(_ outcome: MethodOutcome) -> some View {
        switch outcome {
        case .value(let value, let unit, let confidence, let isOutOfRange):
            let number = value.formatted(.number.precision(.fractionLength(0...2)))
            Text(unit.isEmpty ? number : "\(number) \(unit)").font(.title.bold())
            if unit.isEmpty { note("沒有讀到單位") }
            if isOutOfRange { note("指針超出刻度範圍") }
            note(confidence.map { "信心：\($0.title)" } ?? "這個模型不提供信心程度")
        case .noReading(let reason):
            failure("讀不到數值")
            note(reason.explanation)
        case .unclearAnswer(let answer):
            failure("回答中沒有明確的數值")
            if !answer.isEmpty { note("模型回答：\(answer)") }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(text).foregroundStyle(.secondary)
        }
    }

    private func failure(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle").font(.title3.bold())
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary)
    }

    private static func seconds(_ duration: Duration) -> String {
        "\((duration / .seconds(1)).formatted(.number.precision(.fractionLength(1)))) 秒"
    }

    private static func explanation(of error: any Error) -> String {
        switch error {
        case is DialObservationError: "無法從這張照片讀出錶盤。"
        case is VisionModelError: "App 內建的辨識模型不完整。請重新安裝 App。"
        case is GaugeReadingError: "無法讀取這張照片的內容。請選擇其他照片。"
        default: "發生錯誤：\(error.localizedDescription)"
        }
    }
}

extension ReadingConfidence {
    fileprivate var title: String {
        switch self {
        case .high: "高"
        case .medium: "中"
        case .low: "低，請自行確認指針位置"
        }
    }
}

extension PartialGaugeAnalysis.Reason {
    fileprivate var explanation: String {
        switch self {
        case .dialNotFound: "照片中找不到錶盤。"
        case .tooFewMarks: "能確認的刻度數字太少，無法換算讀值。"
        case .needleNotFound: "找不到明確的指針。"
        case .needleBeyondMarks: "指針所在的位置沒有讀到足夠的刻度數字。"
        }
    }
}
