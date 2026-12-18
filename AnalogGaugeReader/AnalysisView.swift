import GaugeCore
import GaugeMLX
import SwiftUI

/// Shows the analysis of one photo while it runs, and how it ended.
struct AnalysisView: View {
    let photo: GaugePhoto
    let model: GaugeAnalysisModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        // Side by side on a phone in landscape, so that 取消 is visible without scrolling.
        let isCompact = verticalSizeClass == .compact
        let layout = isCompact
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
            : AnyLayout(VStackLayout(spacing: 24))
        ScrollView {
            VStack(spacing: isCompact ? 12 : 24) {
                if DialReaders.isDemo {
                    Label("模擬器示範資料", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.yellow.opacity(0.3), in: .capsule)
                }
                layout {
                    Image(photo.image, scale: 1, label: Text("所選的儀表照片"))
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: isCompact ? 240 : 280)
                    VStack(spacing: isCompact ? 12 : 24) { content }
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: isCompact ? 800 : 480)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // While it runs, 取消 is the way back.
        .navigationBarBackButtonHidden(isRunning)
        .onAppear { if case .idle = model.state { model.start(photo.image) } }
        .onDisappear { model.cancel() }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle:
            EmptyView()
        case .running(let stage):
            AnalysisProgressView(stage: stage)
            Button(role: .cancel) {
                model.cancel()
                dismiss()
            } label: {
                Text("取消").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        case .finished(.reading(let analysis)):
            // The full result screen arrives with US-015.
            Text("\(analysis.reading.value.formatted(.number.precision(.fractionLength(1)))) \(analysis.reading.unit)")
                .font(.largeTitle.bold())
        case .finished(.needsCalibration(let partial)):
            failure(title: "需要人工校正", reason: partial.reason.explanation)
        case .failed(let error):
            failure(title: "無法完成分析", reason: Self.explanation(of: error))
        }
    }

    private func failure(title: String, reason: String) -> some View {
        VStack(spacing: 12) {
            Label(title, systemImage: "exclamationmark.circle")
                .font(.title3.bold())
            Text(reason)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.bottom, 12)
            Button {
                model.start(photo.image)
            } label: {
                Text("重試").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            // Calibrating by hand arrives with US-017.
            Button {} label: {
                Text("手動校正").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(true)
        }
        .controlSize(.large)
    }

    private var isRunning: Bool {
        if case .running = model.state { true } else { false }
    }

    private var title: String {
        switch model.state {
        case .idle, .running: "分析中"
        case .finished(.reading): "結果"
        case .finished(.needsCalibration), .failed: "分析未完成"
        }
    }

    private static func explanation(of error: any Error) -> String {
        switch error {
        case is DialObservationError:
            "無法從這張照片讀出錶盤。請正對錶盤、避開反光，再拍一張。"
        case is VisionModelError:
            "App 內建的辨識模型不完整。請重新安裝 App。"
        case is GaugeReadingError:
            "無法讀取這張照片的內容。請選擇其他照片。"
        default:
            "分析時發生錯誤：\(error.localizedDescription)"
        }
    }
}

private struct AnalysisProgressView: View {
    let stage: GaugeReadingStage

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(GaugeReadingStage.allCases, id: \.self) { step in
                HStack(spacing: 12) {
                    Group {
                        if step < stage {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if step == stage {
                            ProgressView()
                        } else {
                            Image(systemName: "circle").foregroundStyle(.tertiary)
                        }
                    }
                    .frame(width: 28)
                    Text(step.title)
                        .fontWeight(step == stage ? .semibold : .regular)
                        .foregroundStyle(step > stage ? .secondary : .primary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(step.title)
                .accessibilityValue(step < stage ? "已完成" : step == stage ? "進行中" : "等待中")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16))
    }
}

extension GaugeReadingStage {
    fileprivate var title: String {
        switch self {
        case .loadingModel: "載入模型"
        case .readingDial: "讀取刻度"
        case .findingNeedle: "計算指針"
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
