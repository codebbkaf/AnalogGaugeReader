import AVFoundation
import Combine
import SwiftUI

struct CameraView: View {
    let onCapture: (GaugePhoto) -> Void

    @State private var model = CameraModel()
    @State private var startAttempt = 0
    /// Counts presses of the shutter button; each one starts the capture task.
    @State private var captureRequest = 0
    @State private var isCapturing = false
    @State private var isCaptureErrorPresented = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("拍照")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarColorScheme(isFinderVisible ? .dark : nil, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                }
        }
        .task(id: startAttempt) { await model.start() }
        .task(id: captureRequest) { await capture() }
        .onDisappear { model.stop() }
        .onReceive(
            NotificationCenter.default.publisher(
                for: AVCaptureSession.runtimeErrorNotification, object: model.session
            ).receive(on: DispatchQueue.main)
        ) { _ in model.sessionFailed() }
        .alert("無法拍照", isPresented: $isCaptureErrorPresented) {
            Button("好") {}
        } message: {
            Text("相機沒有拍到照片，請再試一次。")
        }
    }

    /// The finder is black in light mode too, so the title above it has to be light.
    private var isFinderVisible: Bool {
        if case .running = model.state { true } else { false }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .starting:
            ProgressView("正在啟動相機…")
        case .running(let camera):
            CameraFinder(isCapturing: isCapturing) {
                isCapturing = true
                captureRequest += 1
            } preview: {
                CameraPreview(session: model.session, camera: camera) {
                    model.captureRotationAngle = $0
                }
            }
        case .denied:
            ContentUnavailableView {
                Label("無法使用相機", systemImage: "camera.fill")
            } description: {
                Text("拍攝儀表需要相機權限，但目前沒有允許。請在「設定」中開啟「相機」，或返回改從相簿選取照片。")
            } actions: {
                Button("前往「設定」") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
            }
        case .restricted:
            ContentUnavailableView(
                "無法使用相機", systemImage: "camera.fill",
                description: Text("這部裝置的「螢幕使用時間」或管理設定限制了相機。請返回改從相簿選取照片。"))
        case .failed:
            ContentUnavailableView {
                Label("無法啟動相機", systemImage: "exclamationmark.triangle")
            } description: {
                Text("相機可能正由其他 App 使用。請稍後再試，或返回改從相簿選取照片。")
            } actions: {
                Button("再試一次") { startAttempt += 1 }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    /// Closing the screen cancels this, so a late photo is dropped.
    private func capture() async {
        guard isCapturing else { return }
        let photo = try? await model.capture()
        guard !Task.isCancelled else { return }
        isCapturing = false
        if let photo { onCapture(photo) } else { isCaptureErrorPresented = true }
    }
}

/// The camera picture with the aiming circle, the hint and the shutter button.
struct CameraFinder<Preview: View>: View {
    let isCapturing: Bool
    let takePhoto: () -> Void
    @ViewBuilder let preview: Preview
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        // The button sits beside the picture on a phone in landscape, to leave room for it.
        let layout = verticalSizeClass == .compact
            ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 16))
        layout {
            preview
                .overlay { aimingCircle }
                .overlay(alignment: .top) {
                    Text("請正對錶盤")
                        .font(.headline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.6), in: .capsule)
                        .padding(.top, 8)
                }
            shutterButton
        }
        .padding(verticalSizeClass == .compact ? .trailing : .bottom)
        .foregroundStyle(.white)
        .background(.black)
        .environment(\.colorScheme, .dark)
    }

    private var aimingCircle: some View {
        GeometryReader { proxy in
            // Photos are 4:3 and fitted into the view, so this is their shorter side.
            let short = min(proxy.size.width, proxy.size.height)
            let long = max(proxy.size.width, proxy.size.height)
            Circle()
                .stroke(.white, style: StrokeStyle(lineWidth: 3, dash: [12, 8]))
                .shadow(color: .black, radius: 2)
                .frame(width: min(short, long * 0.75) * 0.85)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var shutterButton: some View {
        Button(action: takePhoto) {
            ZStack {
                Circle().stroke(lineWidth: 4)
                if isCapturing { ProgressView().tint(.white) } else { Circle().padding(8) }
            }
            .frame(width: 72, height: 72)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(isCapturing)
        .accessibilityLabel("拍照")
    }
}
