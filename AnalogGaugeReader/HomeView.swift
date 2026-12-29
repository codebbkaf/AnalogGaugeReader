import SwiftUI

struct HomeView: View {
    let isCameraAvailable: Bool
    let takePhoto: () -> Void
    let choosePhoto: () -> Void
    let startLiveGauge: () -> Void
    let takeSevenSegmentPhoto: () -> Void
    let chooseSevenSegmentPhoto: () -> Void
    let startLiveSevenSegment: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "gauge.with.needle")
                    .font(.system(size: 72))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("拍下或選取一張指針式儀表的照片。照片不會離開這支裝置。")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)

                VStack(spacing: 12) {
                    Button(action: takePhoto) {
                        Label("拍照", systemImage: "camera").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!isCameraAvailable)

                    if !isCameraAvailable {
                        Text("這部裝置沒有可用的相機，請改從相簿選取照片。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    Button(action: choosePhoto) {
                        Label("從相簿選取", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button(action: startLiveGauge) {
                        Label("即時辨識", systemImage: "video").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)

                Divider()

                VStack(alignment: .leading, spacing: 12) {
                    Label("七段顯示器", systemImage: "textformat.123").font(.headline)
                    Text("讀取電子溫度計、電表等七段顯示器上的數字，包含小數點與負號。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button(action: takeSevenSegmentPhoto) {
                            Label("拍照", systemImage: "camera").frame(maxWidth: .infinity)
                        }
                        .disabled(!isCameraAvailable)
                        .accessibilityLabel("七段顯示器：拍照")
                        Button(action: chooseSevenSegmentPhoto) {
                            Label("從相簿選取", systemImage: "photo.on.rectangle")
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityLabel("七段顯示器：從相簿選取")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    Button(action: startLiveSevenSegment) {
                        Label("即時辨識", systemImage: "video").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityLabel("七段顯示器：即時辨識")
                }

                Divider()

                VStack(alignment: .leading, spacing: 12) {
                    Label("今日任務模擬（MCP 展示）", systemImage: "checklist").font(.headline)
                    Text("內建語言模型只透過 App 內的 MCP 工具，自動讀取照片、填寫並送出今日任務單。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    NavigationLink {
                        TaskSimulationView()
                    } label: {
                        Label("開啟今日任務模擬", systemImage: "play.rectangle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
            .frame(maxWidth: 480)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("儀表讀取")
    }
}

#Preview {
    NavigationStack { HomeView(
            isCameraAvailable: true, takePhoto: {}, choosePhoto: {}, startLiveGauge: {},
            takeSevenSegmentPhoto: {},
            chooseSevenSegmentPhoto: {}, startLiveSevenSegment: {}) }
}
