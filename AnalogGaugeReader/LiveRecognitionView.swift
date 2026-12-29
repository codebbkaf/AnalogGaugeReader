import AVFoundation
import Combine
import GaugeCore
import SwiftUI

/// Reads frame after frame from the camera and ranks the values by votes. After 停止 the user
/// picks the value from the full ranking.
struct LiveRecognitionView: View {
    let recognizer: LiveRecognizer

    @State private var model = LiveRecognitionModel()
    @State private var wasInterrupted = false
    @Environment(\.openURL) private var openURL

    /// Rows shown while reading; all rows after stopping.
    private static let liveRows = 5

    var body: some View {
        VStack(spacing: 0) {
            picture
                .frame(maxWidth: .infinity)
                .frame(height: 240)
                .background(.black)
            List {
                Section("參與辨識的模型") {
                    ForEach(recognizer.models, id: \.self) { Text($0).font(.subheadline) }
                }
                Section { statistics }
                if wasInterrupted {
                    Section { InterruptedNote() }
                }
                ranking
                if let selected = model.selected {
                    Section {
                        Text("已選擇：\(selected.display)（\(selected.votes) 票）")
                            .font(.headline)
                            .foregroundStyle(.tint)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Group {
                if model.phase == .running {
                    Button(role: .destructive) { model.stop() } label: {
                        Label("停止", systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button { model.restart(recognizer) } label: {
                        Label("重新開始", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
            .frame(maxWidth: 480)
            .padding()
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .navigationTitle(recognizer.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { model.start(recognizer) }
        .onDisappear {
            model.stop()
            recognizer.release()
        }
        // No GPU work and no camera in the background.
        .runsModelsInForegroundOnly(
            isRunning: model.phase == .running, wasInterrupted: $wasInterrupted
        ) { model.stop() }
        .onReceive(
            NotificationCenter.default.publisher(
                for: AVCaptureSession.runtimeErrorNotification, object: model.camera.session
            ).receive(on: DispatchQueue.main)
        ) { _ in model.camera.sessionFailed() }
    }

    // MARK: Picture

    @ViewBuilder private var picture: some View {
        if model.phase == .stopped {
            Label("相機已關閉", systemImage: "video.slash")
                .foregroundStyle(.white.opacity(0.7))
        } else if model.usesTestFrames {
            ZStack(alignment: .top) {
                if let frame = model.testFrame {
                    Image(decorative: frame, scale: 1).resizable().scaledToFit()
                }
                Text("模擬器沒有相機：每 0.3 秒輪流送出內建測試圖片")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.6), in: .capsule)
                    .padding(.top, 6)
            }
        } else {
            camera
        }
    }

    @ViewBuilder private var camera: some View {
        switch model.camera.state {
        case .starting:
            ProgressView("正在啟動相機…").tint(.white).foregroundStyle(.white)
        case .running(let device):
            CameraPreview(session: model.camera.session, camera: device) {
                model.frames.setCaptureRotation($0)
            }
        case .denied:
            VStack(spacing: 8) {
                Label("無法使用相機", systemImage: "camera.fill").font(.headline)
                Text("即時辨識需要相機權限，但目前沒有允許。請在「設定」中開啟「相機」。")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                Button("前往設定") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
            }
            .foregroundStyle(.white)
            .padding()
        case .restricted:
            Text("這部裝置的「螢幕使用時間」或管理設定限制了相機。")
                .font(.footnote)
                .foregroundStyle(.white)
                .padding()
        case .failed:
            VStack(spacing: 8) {
                Text("無法啟動相機，可能正由其他 App 使用。")
                    .font(.footnote)
                Button("重新開始") { model.restart(recognizer) }
                    .buttonStyle(.borderedProminent)
            }
            .foregroundStyle(.white)
            .padding()
        }
    }

    // MARK: Results

    private var statistics: some View {
        HStack {
            statistic("已辨識", "\(model.tally.frames) 張")
            statistic("未讀到", "\(model.tally.unreadFrames) 張")
            statistic("最近一張", model.lastDuration.map {
                String(format: "%.2f 秒", Double($0.components.seconds)
                    + Double($0.components.attoseconds) / 1e18)
            } ?? "—")
        }
    }

    private func statistic(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var ranking: some View {
        let isRunning = model.phase == .running
        let rows = model.tally.ranking
        Section {
            if rows.isEmpty {
                Text(isRunning ? "等待第一個讀值…" : "沒有讀到任何數值。")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array((isRunning ? rows.prefix(Self.liveRows) : rows[...]).enumerated()),
                    id: \.element.id) { place, row in
                if isRunning {
                    RankingRow(place: place + 1, row: row, isSelected: false)
                } else {
                    Button { model.selected = row } label: {
                        RankingRow(place: place + 1, row: row, isSelected: model.selected == row)
                    }
                    .tint(.primary)
                }
            }
        } header: {
            Text(isRunning ? "即時排行（前 \(Self.liveRows) 名）" : "完整排行")
        } footer: {
            if !isRunning, !rows.isEmpty { Text("點一列選定該數值。") }
        }
    }
}

private struct RankingRow: View {
    let place: Int
    let row: LiveVoteRow
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("\(place).").monospacedDigit().foregroundStyle(.secondary)
            Text(row.display).font(.body.monospacedDigit().weight(.semibold))
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(row.votes) 票 · \(row.percent, format: .number.precision(.fractionLength(0)))%")
                    .monospacedDigit()
                Text("平均信心 \(row.meanConfidence * 100, format: .number.precision(.fractionLength(0)))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if isSelected {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
            }
        }
        .contentShape(.rect)
    }
}
